<script lang="ts">
	import './layout.css';
	import favicon from '$lib/assets/favicon.svg';
	import { ModeWatcher, mode } from 'mode-watcher';
	import { HugeiconsIcon } from '@hugeicons/svelte';
	import {
		CheckmarkCircle02Icon,
		AlertCircleIcon,
		InformationCircleIcon,
		Cancel01Icon
	} from '@hugeicons/core-free-icons';
	import { browser } from '$app/environment';
	import { afterNavigate, goto } from '$app/navigation';
	import { page } from '$app/state';
	import { ArrowLeft01Icon } from '@hugeicons/core-free-icons';
	import { cancelRestore, restoreTo } from '$lib/scrollrestore';
	import { onMount } from 'svelte';
	import { installHaptics } from '$lib/haptics';
	import { flags, watchFlags } from '$lib/flags.svelte';
	import { fly } from 'svelte/transition';
	import { cubicOut } from 'svelte/easing';
	import {
		appearance,
		applyArtworkAccent,
		prewarmArtworkAccent,
		refreshArtworkAccent,
		initTheme
	} from '$lib/theme.svelte';
	import { loadAppIcon } from '$lib/appicon.svelte';
	import { thumb } from '$lib/thumb';
	import { t } from '$lib/i18n.svelte';
	import { blockForeignDrag, dragScroll } from '$lib/dnd';
	import { pullToRefresh } from '$lib/gestures';
	import { suppressNative } from '$lib/menu';
	import MobileTabBar from '$lib/components/MobileTabBar.svelte';
	import PlayerBar from '$lib/components/PlayerBar.svelte';
	import PlayerSheet, { type PlayerSheetTab } from '$lib/components/PlayerSheet.svelte';
	import SleepTimer, { sleep } from '$lib/components/SleepTimer.svelte';
	import AddToPlaylist from '$lib/components/AddToPlaylist.svelte';
	import NewPlaylistDialog from '$lib/components/NewPlaylistDialog.svelte';
	import SettingsDialog from '$lib/components/SettingsDialog.svelte';
	import TempoPitchDialog from '$lib/components/TempoPitchDialog.svelte';
	import ShareDialog from '$lib/components/ShareDialog.svelte';
	import ChannelPicker from '$lib/components/ChannelPicker.svelte';
	import LinkDialog from '$lib/components/LinkDialog.svelte';
	import ImportDialog from '$lib/components/ImportDialog.svelte';
	import { handleImportDrop, initImport } from '$lib/import.svelte';
	import NowPlaying from '$lib/components/NowPlaying.svelte';
	import VideoSurface from '$lib/components/VideoSurface.svelte';
	import { Button } from '$lib/components/ui/button';
	import { auth, initApp, np, playback, prefs, refreshView, ui } from '$lib/player.svelte';
	import { isLocalId, setWebviewOpaque } from '$lib/api';
	import { video } from '$lib/video.svelte';
	import { getCurrentWindow } from '@tauri-apps/api/window';
	import { initWin, windowCorners } from '$lib/win.svelte';
	import { initZoom } from '$lib/zoom.svelte';
	import { initErrorLog } from '$lib/errlog';
	import SplashScreen from '$lib/components/SplashScreen.svelte';

	// SvelteKit's `snapshot` keys a saved scroll to the *history entry*: two visits to the same URL
	// each restore the position they left at, where a URL→scroll Map would collapse both onto the
	// last save. Kit 2.69 reads `.snapshot` off the bound component *instance* (the generated
	// root.svelte does `bind:this`), so it must be exported from this script, not the module. This
	// covers every route that scrolls `<main>` (`$lib/scrollrestore`); /playlist/[id] scrolls its
	// own container and exports a snapshot of its own.
	let scroller = $state<HTMLElement | null>(null);
	export const snapshot = {
		capture: () => (scroller ? scroller.scrollTop : null),
		restore: (y: unknown) => {
			if (!scroller || typeof y !== 'number') return;
			restoreTo(scroller, y);
		}
	};
	afterNavigate((nav) => {
		if (!scroller || !nav.to) return;
		// Kit invokes snapshot.restore after afterNavigate on its own, so back/forward needs
		// nothing here. Direct navigation (a link, the sidebar, a fresh history entry) starts at
		// the top instead.
		if (nav.type === 'popstate') return;
		// A direct navigation mid-restore must kill the settle loop — a link clicked while the
		// previous page's restore was still re-applying would otherwise keep writing y beneath it.
		cancelRestore();
		scroller.scrollTop = 0;
	});

	let { children } = $props();
	// First paint while the window is still hidden (`visible: false` → `show_main`): splash is already
	// in the DOM so reveal never flashes an empty shell. The mini window loads this same SPA — skip it.
	let splash = $state(
		browser && (() => {
			try {
				return getCurrentWindow().label !== 'mini';
			} catch {
				return true;
			}
		})()
	);
	// Queue and lyrics toggle independently and both float over the page rather than docking into
	// it — two docked columns squeezed the content down to an unusable strip. At lg+ they sit side
	// by side over the content; narrower, they stack (see QueuePanel / LyricsPanel).
	// Comments take the lyrics' slot rather than a third column, so the two are exclusive with each
	// other (opening one closes the other) and everything that offsets for "the lyrics panel" counts
	// either as that one slot.
	let playerSheet = $state<PlayerSheetTab | null>(null);
	const showQueue = $derived(playerSheet === 'queue');
	const showLyrics = $derived(playerSheet === 'lyrics');
	const showComments = $derived(playerSheet === 'comments');
	const tabbed = $derived(np.open && appearance.tabbedPlayer);

	// Has the page under the navigation bar scrolled? Scroll events do not bubble, so this listens in
	// the capture phase and ignores rails (they scroll sideways and sit at scrollTop 0).
	let navScrolled = $state(false);
	function noteScroll(e: Event) {
		const el = e.target as HTMLElement;
		if (!el || el.scrollHeight <= el.clientHeight + 1) return;
		navScrolled = el.scrollTop > 4;
	}
	$effect(() => {
		page.url.pathname;
		navScrolled = false;
	});

	function openSheet(tab: PlayerSheetTab) {
		if (tab === 'comments' && !flags.comments) return;
		playerSheet = playerSheet === tab ? null : tab;
	}
	function closeSheet() {
		playerSheet = null;
	}
	// A local file has no YouTube comments, and the bar and the view hide their comments buttons for
	// it, so nothing could close them: comments count as closed. Docked, the panel goes; tabbed, the
	// view goes back to the tab that was open before comments. Opened again on a YouTube track as usual.
	let tabBeforeComments = $state<'queue' | 'lyrics'>('queue');
	$effect(() => {
		if (np.tab !== 'comments') tabBeforeComments = np.tab;
	});
	// Switched off remotely while open: close it the same way.
	$effect(() => {
		if (flags.comments) return;
		if (playerSheet === 'comments') playerSheet = 'queue';
		if (np.tab === 'comments') np.tab = tabBeforeComments;
	});
	$effect(() => {
		if (!playback.now || !isLocalId(playback.now.videoId)) return;
		if (playerSheet === 'comments') playerSheet = 'queue';
		if (np.tab === 'comments') np.tab = tabBeforeComments;
	});

	// "Adapt colors to artwork": re-run on every track change and on the toggle itself. The 120px
	// cover is the one the player bar has already loaded, so this costs no extra request. A Matugen
	// palette owns every colour while it's on, so the artwork stands down.
	const artworkTint = $derived(appearance.artworkAccent && !appearance.matugen);
	$effect(() => {
		applyArtworkAccent(artworkTint ? thumb(playback.now?.thumbnail, 120) : null);
	});
	// The accent is banded against the active theme (a cover's colour that reads on a light page is
	// mud on a dark one, #137), so flipping light/dark has to re-derive it from the same cover.
	$effect(() => {
		refreshArtworkAccent(mode.current === 'dark');
	});
	// Same colour, one track early. Reading it off the queue instead of the track change means the
	// palette starts moving on the frame the artwork swaps, not after a fetch and a decode.
	$effect(() => {
		if (!artworkTint) return;
		const q = playback.queue;
		prewarmArtworkAccent(thumb(q.items[q.currentIndex + 1]?.thumbnail, 120));
	});

	// The mini player runs this same SPA in a second window (Rust `mini.rs`), so the window label is
	// what tells the two apart: `mini` gets the widget instead of the app chrome, and none of the
	// routes below it are ever rendered. Constant for the window's lifetime.

	// Linux: the webview keeps an alpha channel so the desktop shows where the page paints nothing,
	// and GTK pays for that channel on every frame (lib.rs `set_webview_opaque`, 3.2 ms a frame
	// against 1.1). The page only leaves pixels empty at the corners it rounds and in the box mpv
	// draws a music video under, so the channel goes while neither is up: maximized, theater mode,
	// a system frame. Going back is not awaited: when the window un-maximizes, its corners are
	// black for the frame or two the call takes to land.
	$effect(() => {
		setWebviewOpaque(windowCorners() === '' && !video.hole).catch(() => {});
	});

	// Apply the saved accent color before the first paint (ssr=false → nothing renders until now).
	if (browser) initTheme();
	// The custom app icon (#173) is a file on disk, so the titlebar has to ask Rust for it.
	if (browser) loadAppIcon();

	// Pages pushed on top of a tab get a back button. Hero pages (cover/artist art at the top) float
	// it over the art; list-like pages reserve a row for it so it never covers their title.
	const HERO_PUSHED = /^\/(album|artist|playlist)\//;
	const FLOW_PUSHED = /^\/(list|history)(\/|$)/;
	const showBack = $derived(HERO_PUSHED.test(page.url.pathname) || FLOW_PUSHED.test(page.url.pathname));
	const backSpacer = $derived(FLOW_PUSHED.test(page.url.pathname));
	function goBack() {
		if (history.length > 1) history.back();
		else goto('/');
	}
	// Swipe right from the left edge to pop, like a native navigation stack. Only on pages that show
	// the back button, and not while a sheet/dialog/Now Playing is over the page.
	const sleepOpen = () => sleep.open;
	let swipe: { x: number; y: number } | null = null;
	function swipeStart(e: TouchEvent) {
		const t0 = e.touches[0];
		const blocked = np.open || ui.settingsOpen || playerSheet || sleepOpen();
		swipe = showBack && !blocked && e.touches.length === 1 && t0.clientX < 28 ? { x: t0.clientX, y: t0.clientY } : null;
	}
	function swipeEnd(e: TouchEvent) {
		if (!swipe) return;
		const t0 = e.changedTouches[0];
		const dx = t0.clientX - swipe.x;
		const dy = Math.abs(t0.clientY - swipe.y);
		swipe = null;
		if (dx > 70 && dx > dy * 1.5) goBack();
	}

	// Wire the Tauri event bridge once for the whole app; teardown on destroy. Check for an update
	// on every app open (silent unless one exists).
	onMount(() => {
		// Before the mini-window bail-out: both windows run this SPA and both can throw.
		initErrorLog();
		// First: it reveals the window (see initWin).
		const teardownWin = initWin();
		const teardownApp = initApp();
		const teardownZoom = initZoom();
		initImport();
		const teardownFlags = watchFlags();
		const teardownHaptics = installHaptics();
		return () => {
			teardownHaptics();
			teardownFlags();
			teardownApp();
			teardownWin();
			teardownZoom();
		};
	});
</script>

<!-- oncontextmenu: the app's own menus handle their right-click and stop the event, so anything
     that reaches the window is a place where WebKit would have offered back / reload / inspect.
     Text fields and selections keep the native menu (see `suppressNative`). -->
<!-- A Spotify export, CSV or link dropped anywhere opens the import (#375); anything else foreign is
     refused as before. -->
<svelte:window
	ontouchstart={swipeStart}
	ontouchend={swipeEnd}
	ontouchcancel={() => (swipe = null)}
	ondragover={blockForeignDrag}
	ondrop={(e) => handleImportDrop(e) || blockForeignDrag(e)}
	oncontextmenu={suppressNative}
/>

<svelte:head><link rel="icon" href={favicon} /></svelte:head>
<ModeWatcher defaultMode="dark" />

{#if splash}
	<SplashScreen ondone={() => (splash = false)} />
{/if}

	<!-- The window itself is transparent; this root paints the background and, when not maximized,
	     rounds the corners (the compositor can't round an undecorated window for us on Linux).
	     Theater mode counts as maximized here: it is fullscreen, and rounding it clips the corners
	     of a view that is meant to reach every edge (#139). With a system frame (win.chrome), or on
	     Windows 11, the compositor rounds for us, so ours would only fight it (#504).
	     Invisible while theater mode shows mpv's picture: theater is transparent over the hole, and
	     the titlebar, sidebar or player bar under it would paint over the video. -->
	<div
		data-app-shell
		data-mobile=""
		data-video-hole={video.hole ? '' : undefined}
		class="relative flex h-dvh flex-col overflow-hidden text-foreground {video.hole
			? ''
			: 'bg-background'} {windowCorners()} {ui.theaterOpen && video.hole ? 'invisible' : ''}"
	>
		{#if video.hole}
			<div
				aria-hidden="true"
				class="pointer-events-none visible absolute -z-10 rounded-2xl"
				style="left:{video.hole.x}px;top:{video.hole.y}px;width:{video.hole.w}px;height:{video.hole
					.h}px;box-shadow:0 0 0 100vmax var(--background)"
			></div>
		{/if}
		<!-- Now Playing fills this region above the tab bar (full width). -->
		<div
			class="relative flex min-h-0 flex-1 flex-col"
			style={showBack ? '--nav-h: calc(env(safe-area-inset-top) + 3.5rem)' : undefined}
			onscrollcapture={noteScroll}
		>
			<main
				data-app-main
				class="min-w-0 flex-1 overflow-y-auto overflow-x-hidden overscroll-y-contain {video.hole ? 'invisible' : ''}"
				style="padding-top: env(safe-area-inset-top); padding-left: env(safe-area-inset-left); padding-right: env(safe-area-inset-right)"
				bind:this={scroller}
				{@attach dragScroll}
				{@attach pullToRefresh(refreshView, () => page.url.pathname === '/' || page.url.pathname === '/library')}
			>
				{#if backSpacer}<div aria-hidden="true" class="h-12"></div>{/if}
				{#key `${auth.epoch}:${ui.epoch}`}
					{@render children()}
				{/key}
			</main>
			{#if showBack && navScrolled}
				<!-- Once the page has scrolled, whatever passes under the back button and the page bar is
				     covered, so rows and sticky headers never show through or sit under the buttons. -->
				<div
					aria-hidden="true"
					class="pointer-events-none absolute inset-x-0 top-0 z-20 border-b border-border/40 bg-background/95 backdrop-blur-md"
					style="height: var(--nav-h)"
				></div>
			{/if}
			{#if showBack}
				<button
					type="button"
					onclick={goBack}
					aria-label={t('common.back')}
					class="absolute z-30 flex size-11 items-center justify-center rounded-full bg-background/60 text-foreground shadow-md ring-1 ring-foreground/10 backdrop-blur-md active:scale-95"
					style="top: calc(env(safe-area-inset-top) + 0.25rem); left: max(0.75rem, env(safe-area-inset-left))"
				>
					<HugeiconsIcon icon={ArrowLeft01Icon} class="h-6 w-6" />
				</button>
			{/if}
			{#if showBack}
				<!-- The other end of the navigation bar: pages put their search, select and ⋯ here (see
				     `toPageBar`). Pointer-transparent between its children, so it never eats a tap meant
				     for the page under it. -->
				<div
					data-page-bar
					class="pointer-events-none absolute z-30 flex items-center justify-end gap-2 [&>*]:pointer-events-auto"
					style="top: calc(env(safe-area-inset-top) + 0.25rem); left: calc(max(0.75rem, env(safe-area-inset-left)) + 3.5rem); right: max(0.75rem, env(safe-area-inset-right))"
				></div>
			{/if}
			{#if !prefs.nativeVideo}<VideoSurface />{/if}
			{#if np.open && playback.now}<NowPlaying
					queueOpen={showQueue}
					lyricsOpen={showLyrics}
					commentsOpen={showComments}
					onQueue={() => openSheet('queue')}
					onLyrics={() => openSheet('lyrics')}
					onComments={() => openSheet('comments')}
				/>{/if}
			{#if playerSheet}
				<PlayerSheet
					tab={playerSheet}
					onTab={(t) => (playerSheet = t)}
					onClose={closeSheet}
				/>
			{/if}
		</div>
		<!-- Mini player in-flow; tab bar is fixed so it stays above Settings and sheets. -->
		<div class="relative z-30 shrink-0">
			{#if playback.now && !np.open}
				<div in:fly={{ y: 64, duration: 250, easing: cubicOut }}>
					<PlayerBar
						onToggleQueue={() => openSheet('queue')}
						queueOpen={showQueue}
						onToggleLyrics={() => openSheet('lyrics')}
						lyricsOpen={showLyrics}
						onToggleComments={() => openSheet('comments')}
						commentsOpen={showComments}
					/>
				</div>
			{/if}
			<!-- Spacer matching fixed tab bar height -->
			<div
				aria-hidden="true"
				style="height: calc(var(--tabbar-h) + max(0.15rem, env(safe-area-inset-bottom)))"
			></div>
		</div>
		<MobileTabBar />
	</div>

	<!-- Theater mode covers everything, titlebar included, and puts the window in fullscreen for as
	     long as it is mounted. Nothing playing means nothing to show, and that guard is also what
	     closes it (and leaves fullscreen) when the queue runs out. -->

	<SleepTimer />
	<AddToPlaylist />
	<NewPlaylistDialog />
	<ShareDialog />
	<SettingsDialog />
	<TempoPitchDialog bind:open={ui.tempoPitchOpen} />
	<ChannelPicker />
	<LinkDialog />
	<ImportDialog />

	<!-- The toast runs at z-[100]: dialogs and menus sit at z-50 and portal to <body>, so a z-50 toast
	     would lose the tie on DOM order and hide behind an open modal. -->
	{#if ui.toast}
		{@const t = ui.toast}
		<div
			transition:fly={{ y: 16, duration: 220, easing: cubicOut }}
			class="fixed bottom-40 left-1/2 z-[100] flex -translate-x-1/2 items-center gap-2 rounded-lg border bg-card px-4 py-2 text-sm shadow-lg"
		>
			<!-- Three branches instead of a ternary on `icon`: HugeiconsIcon freezes `icon` at mount, so a
			     new toast replacing a visible one would keep the old glyph. -->
			{#if t.kind === 'success'}
				<HugeiconsIcon icon={CheckmarkCircle02Icon} class="h-4 w-4 shrink-0 text-primary" />
			{:else if t.kind === 'error'}
				<HugeiconsIcon icon={AlertCircleIcon} class="h-4 w-4 shrink-0 text-destructive" />
			{:else}
				<HugeiconsIcon
					icon={InformationCircleIcon}
					class="h-4 w-4 shrink-0 text-muted-foreground"
				/>
			{/if}
			{t.msg}
		</div>
	{/if}

