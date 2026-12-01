<script lang="ts">
	import { fade, fly, scale } from 'svelte/transition';
	import { cubicOut } from 'svelte/easing';
	import { beforeNavigate, goto } from '$app/navigation';
	import { HugeiconsIcon } from '@hugeicons/svelte';
	import {
		ArrowDown01Icon,
		FavouriteIcon,
		Comment01Icon,
		Maximize01Icon,
		Minimize01Icon,
		FullScreenIcon,
		Mic01Icon,
		PlayIcon,
		PauseIcon,
		PreviousIcon,
		NextIcon,
		ShuffleIcon,
		RepeatIcon,
		RepeatOne01Icon,
		LeftToRightListBulletIcon,
		Video01Icon,
		VideoOffIcon,
		VolumeHighIcon,
		VolumeMute02Icon
	} from '@hugeicons/core-free-icons';
	import LogoMark from './LogoMark.svelte';
	import { sleep } from './SleepTimer.svelte';
	import { AlarmClockIcon } from '@hugeicons/core-free-icons';
	import * as Tabs from '$lib/components/ui/tabs';
	import * as api from '$lib/api';
	import {
		cycleRepeat,
		np,
		openAddToPlaylist,
		playback,
		prefs,
		toggleNowPlayingRating,
		ui,
		wheelVolume
	} from '$lib/player.svelte';
	import {
		canSwitch,
		claimVideo,
		parkVideo,
		pickVersion,
		setHole,
		showVideo,
		video,
		videoSide
	} from '$lib/video.svelte';
	import { artRoom } from '$lib/artroom.svelte';
	import { typing } from '$lib/shortcuts';
	import { appearance } from '$lib/theme.svelte';
	import { t } from '$lib/i18n.svelte';
	import { isMissingThumb, thumb } from '$lib/thumb';
	import ArtistLine from './ArtistLine.svelte';
	import QueueList from './QueueList.svelte';
	import LyricsView from './LyricsView.svelte';
	import TrackMenu from './TrackMenu.svelte';
	import { flags } from '$lib/flags.svelte';
	import CommentsView from './CommentsView.svelte';
	import Ambient from './Ambient.svelte';
	import CoverLyric from './CoverLyric.svelte';

	// Off in settings, this view drops its tabs and the queue/lyrics panels stay in charge of both
	// (see +layout): they paint above this (z-30 over z-20), so all this needs is to hand back the
	// width they take at lg+ instead of letting them cover a third of the artwork. Below lg they're
	// a scrimmed overlay and there's nothing to shrink into. In tabbed mode both are always closed.
	// `lyricsOpen` is the lyrics/comments slot: the comments panel takes the lyrics' place, so either
	// one open counts as that one panel.
	// `onLyrics` opens the lyrics panel, which +layout owns: the lyric line's click when untabbed.
	let {
		queueOpen,
		lyricsOpen,
		commentsOpen = false,
		onQueue,
		onLyrics,
		onComments
	}: {
		queueOpen: boolean;
		lyricsOpen: boolean;
		commentsOpen?: boolean;
		onQueue?: () => void;
		onLyrics: () => void;
		onComments?: () => void;
	} = $props();
	const tabbed = $derived(appearance.tabbedPlayer);
	// The two layouts (Settings > Appearance > Classic player layout). One component, so both
	// share every behaviour below: the video hole, the backdrop click, the wheel volume, Esc. Only
	// the markup differs. The new one is the default, the original is opt-in.
	const stage = $derived(!appearance.classicPlayer);
	// ponytail: mirrors QueuePanel / LyricsPanel's w-80, keep in sync if those change.
	// Mobile sheets cover the view; no side inset.
	const inset = '';

	// Going somewhere means the user wants that page, not this one: minimise. The player bar brings
	// it back. beforeNavigate (not a pathname effect) so clicking the tab you're already on counts.
	beforeNavigate(() => (np.open = false));

	// Clicking the empty space around the artwork closes the view (#302), the way a dialog's
	// backdrop does. `data-np-keep` marks the regions that own their clicks: the picture (with its
	// title, in the new layout), the Song/Video switch, and the queue/lyrics column. Anything added
	// straight to the view outside those closes it.
	// Same press-not-release rule as the player bar: dragging a queue row (or a lyrics scroll) and
	// releasing over the backdrop retargets the click at the common ancestor, which is this. Both
	// ends of the drag are checked, because the retarget happens whichever way it ran: a selection
	// started on the backdrop and finished over the lyrics lands the click here too.
	const keeps = (t: EventTarget | null) => !!(t as Element | null)?.closest?.('[data-np-keep]');
	let pressedKeep = false;
	let releasedKeep = false;
	function onBackdropClick(e: MouseEvent) {
		if (!appearance.emptyClickTogglesPlayer || pressedKeep || releasedKeep || keeps(e.target)) return;
		np.open = false;
	}

	// Enlarged lyrics take the whole view, the picture and the tab strip included. A class swap
	// rather than unmounting the tabs: LyricsView must survive it or it refetches and loses its
	// scroll position.
	let big = $state(false);
	/** The picture's box, for the ambient light to glow around. */
	let picBox = $state<HTMLElement | null>(null);
	$effect(() => {
		if (np.tab !== 'lyrics') big = false; // nothing to enlarge on the queue tab
	});
	// The lyric line under the cover opens the lyrics page: tabbed, the enlarged lyrics tab (Esc
	// steps back to the cover); otherwise the lyrics panel, like the player bar's button.
	function openLyrics() {
		if (!tabbed) return onLyrics();
		np.tab = 'lyrics';
		big = true;
	}

	// Esc steps back one level: out of the enlarged lyrics, then out of the view. A dialog or menu
	// over this one already took the key (bits-ui preventDefaults it), and theater mode, which
	// covers this view, has its own Esc.
	function onKey(e: KeyboardEvent) {
		if (e.key !== 'Escape' || e.defaultPrevented || ui.theaterOpen || typing(e.target)) return;
		e.preventDefault();
		if (big) big = false;
		else np.open = false;
	}

	// Google's CDN doesn't serve every rewritten size for every image (see MediaCard), and at this
	// size a broken-image glyph *is* the page. So step down until one loads: crisp, then the size
	// proven everywhere else in the app, then the 120 the player bar is already showing for this
	// very track, and only then a music note.
	let attempt = $state(0);
	let bgFailed = $state(false);
	$effect(() => {
		playback.now?.thumbnail; // re-arm on every track change
		attempt = 0;
		bgFailed = false;
	});
	const srcs = $derived([720, 400, 120].map((px) => thumb(playback.now?.thumbnail, px)));
	const src = $derived(srcs[attempt]);
	const imgFailed = () => attempt++;

	// New layout: the cover lights the room, a wash baked from it, a mesh off its colour, and a
	// glow behind the picture. Shared with theater mode (`artroom.svelte.ts`). Idle in the original
	// layout, which blurs the 120px cover live instead.
	const room = artRoom(() => stage);

	// New layout: the picture's side. A square spends whichever is smaller of the column's width and the
	// height the title block leaves; a video spends that height at 16:9 instead, which a square's
	// width would leave half empty. The caps stop a 720px cover being stretched across a 4K
	// window, and a video drifting into an empty half.
	// ponytail: 11rem is the block under the picture at its largest (the lyric line's two lines
	// and its gaps, two lines of title, the artist line) added up, not measured. Raise it if that
	// grows. `wantedVideoHeight` in player.svelte.ts mirrors the video budget.
	// Extra headroom for the mobile transport block; tighter when queue/lyrics share the screen.
	const ART_SIDE = $derived.by(() =>
		tabbed
			? 'min(100cqw, 100cqh - 12rem, 14rem)'
			: 'min(100cqw, 100cqh - 4.5rem, 28rem)'
	);
	const VIDEO_SIDE = $derived.by(() =>
		tabbed
			? 'min(100cqw, (100cqh - 12rem) * 16 / 9, 40rem)'
			: 'min(100cqw, (100cqh - 4.5rem) * 16 / 9, 80rem)'
	);

	let seekDrag = $state<number | null>(null);
	const shownPosition = $derived((seekDrag ?? playback.position) / playback.speed);
	const shownDuration = $derived(playback.duration / playback.speed);
	const seekPct = $derived(
		shownDuration > 0 ? Math.min(1, Math.max(0, shownPosition / shownDuration)) : 0
	);
	const shuffleOn = $derived(playback.queue.shuffle ?? false);
	const repeat = $derived(playback.queue.repeat ?? 'off');
	const fmt = (secs: number) => {
		if (!secs || secs < 0) return '0:00';
		const t = Math.floor(secs);
		const h = Math.floor(t / 3600);
		const m = Math.floor((t % 3600) / 60);
		const s = t % 60;
		const mm = h ? m.toString().padStart(2, '0') : `${m}`;
		return `${h ? `${h}:` : ''}${mm}:${s.toString().padStart(2, '0')}`;
	};

	// Clicking the artwork toggles playback, and flashes the action just taken over it so the click
	// visibly did something. Read `paused` before the toggle: the backend event that flips it is a
	// round trip away, and the icon has to be right on the frame the user clicked.
	let flash: 'play' | 'pause' | null = $state(null);
	let flashTimer: ReturnType<typeof setTimeout>;
	function toggle() {
		flash = playback.paused ? 'play' : 'pause';
		clearTimeout(flashTimer);
		flashTimer = setTimeout(() => (flash = null), 220);
		api.togglePause();
	}

	// Scrolling the artwork is the volume, same step as the slider. The level only draws while the
	// gesture is live (plus a second to read it) so the artwork is otherwise untouched.
	let volFlash = $state(false);
	let volTimer: ReturnType<typeof setTimeout>;
	function onWheel(e: WheelEvent) {
		wheelVolume(e);
		volFlash = true;
		clearTimeout(volTimer);
		volTimer = setTimeout(() => (volFlash = false), 1000);
	}

	// The queue row for what's playing: it carries the album link (the title's) and what the ⋮ menu
	// needs, which the now-playing event does not. Matched on videoId so a mid-advance mismatch can't
	// point either at the previous song.
	const currentSong = $derived.by(() => {
		const cur = playback.queue.items[playback.queue.currentIndex];
		return cur?.video_id === playback.now?.videoId ? cur : null;
	});
	const local = $derived(!!playback.now && api.isLocalId(playback.now.videoId));
	const albumId = $derived(!local ? currentSong?.album_id : undefined);

	// Pop the heart once on a like (not an unlike); the animation's end re-arms it.
	let justLiked = $state(false);
	function toggleLike() {
		if (playback.rating !== 'like') justLiked = true;
		toggleNowPlayingRating();
	}

	// Linux: the picture is drawn by mpv underneath the page, and the box below is a hole it shows
	// through (src-tauri/src/nativevideo.rs). Not while the view flies in or out: the box moves every
	// frame then, and the picture underneath cannot follow. The end of the fly is what settles it,
	// never a timer: the fly starts only once the view's first frame is out, so after a slow one a
	// 340 ms timer measured the box mid-flight, and a transform fires no observer to correct it
	// (the picture sat 186 px low). Reopened mid-flight out, the view is the same component flying
	// back in, and that fly's end settles it the same way.
	// Closing pauses this component, and a paused component runs no effects or class updates until
	// the fly is over, so the picture stayed up for all of it. The outro's start is an event, which
	// still fires: it takes the hole away itself, and `inert:` (Svelte sets it on the view for the
	// fly out) paints the view and the box over the picture meanwhile.
	let settled = $state(false);
	let view: HTMLElement;
	$effect(() => {
		// Mounted without a fly (the intro only plays when the view itself opens), so no introend
		// is coming. By the first frame Svelte has started the fly if there is one.
		const frame = requestAnimationFrame(() => {
			if (!view.getAnimations().length) settled = true;
		});
		return () => cancelAnimationFrame(frame);
	});

	/** Report the hole's box whenever it moves, and none while the window is hidden (the tray, the
	 *  mini player): mpv then stops decoding the picture, and picks it up in step on the way back. */
	function holeFor(el: HTMLElement) {
		// Theater mode paints over the whole window, so nobody would see the picture.
		if (!settled || ui.theaterOpen) return;
		const measure = () => {
			if (document.hidden) return setHole(null);
			const r = el.getBoundingClientRect();
			setHole({ x: r.left, y: r.top, w: r.width, h: r.height });
		};
		// The box, the window, and this view: every layout change that moves the box also resizes
		// one of them. The view is the one that only moves it: collapsing the sidebar widens the view
		// and slides the box over at the same size, which left the picture where the box had been.
		const ro = new ResizeObserver(measure);
		ro.observe(el);
		ro.observe(document.documentElement);
		const view = el.closest('[data-np-view]');
		if (view) ro.observe(view);
		// The picture and what sits under it: the lyric line opening or closing under a video
		// changes this group's height, and the group, centred, moves the box without resizing it.
		const group = el.closest('[data-np-keep]');
		if (group) ro.observe(group);
		document.addEventListener('visibilitychange', measure);
		return () => {
			ro.disconnect();
			document.removeEventListener('visibilitychange', measure);
			setHole(null);
		};
	}

	// Cover swipe: sideways = previous / next track. Horizontal only, so it never fights the vertical
	// drag that minimises the view (that one gives up as soon as the move turns sideways).
	let artDx = $state(0);
	let artSwiping = $state(false);
	let artTouch: { x: number; y: number } | null = null;
	function artStart(e: TouchEvent) {
		artTouch = e.touches.length === 1 ? { x: e.touches[0].clientX, y: e.touches[0].clientY } : null;
	}
	function artMove(e: TouchEvent) {
		if (!artTouch) return;
		const dx = e.touches[0].clientX - artTouch.x;
		const dy = e.touches[0].clientY - artTouch.y;
		if (!artSwiping) {
			if (Math.abs(dx) > 12 && Math.abs(dx) > Math.abs(dy) * 1.2) artSwiping = true;
			else return;
		}
		artDx = dx * 0.55; // a little resistance, so it reads as a drag and not a slide
	}
	function artEnd() {
		if (artSwiping && Math.abs(artDx) > 40) {
			if (artDx < 0) api.nextTrack();
			else api.prevTrack();
		}
		artSwiping = false;
		artTouch = null;
		artDx = 0;
	}

	// The cover's side, measured, so the controls under it can be exactly as wide (the CSS version of
	// this lives in ART_SIDE and is only the first-frame fallback).
	// Phone turned on its side: the viewport is wide and only ~400pt tall, so the stacked layout leaves the
	// cover a few points of height (sidePx would be ~0). Lay it out as two columns instead: cover on the
	// left, title and controls on the right.
	let landscape = $state(false);
	$effect(() => {
		const mq = window.matchMedia('(orientation: landscape) and (max-height: 600px)');
		const sync = () => (landscape = mq.matches);
		sync();
		mq.addEventListener('change', sync);
		return () => mq.removeEventListener('change', sync);
	});
	let zoneW = $state(0);
	let zoneH = $state(0);
	const sidePx = $derived(Math.max(0, Math.min(zoneW, zoneH - 68 - (landscape ? 24 : 0), 448)));

	// A queue made of one song names itself after that song: showing it as the "source" only repeats
	// the title right below.
	const fromSource = $derived(
		!!playback.queue.sourceName && playback.queue.sourceName !== playback.now?.title
	);

	// Remaining / total length on the right of the seek bar.
	let showRemaining = $state(false);

	// Sleep timer label under its icon: the countdown while it runs, its name otherwise.
	let sleepNow = $state(Date.now());
	$effect(() => {
		if (!sleep.status.active || sleep.status.endOfTrack) return;
		const id = setInterval(() => (sleepNow = Date.now()), 1000);
		return () => clearInterval(id);
	});
	const sleepLabel = $derived.by(() => {
		if (!sleep.status.active) return t('player.sleep_short');
		if (sleep.status.endOfTrack || sleep.status.endsAt == null) return t('player.sleep_end_short');
		const secs = Math.max(0, Math.round((sleep.status.endsAt - sleepNow) / 1000));
		const m = Math.floor(secs / 60);
		return `${m}:${String(secs % 60).padStart(2, '0')}`;
	});

	// Drag down anywhere (except the seek bar) to minimise, like a sheet.
	let dragY = $state(0);
	let dragging = $state(false);
	let touchY0 = 0;
	let touchX0 = 0;
	let touchTracking = false;
	function dragStart(e: TouchEvent) {
		const el = e.target as HTMLElement | null;
		if (e.touches.length !== 1 || el?.closest('input, [role="slider"]')) return;
		touchTracking = true;
		touchY0 = e.touches[0].clientY;
		touchX0 = e.touches[0].clientX;
	}
	function dragMove(e: TouchEvent) {
		if (!touchTracking) return;
		const dy = e.touches[0].clientY - touchY0;
		const dx = e.touches[0].clientX - touchX0;
		if (!dragging) {
			if (dy > 10 && Math.abs(dy) > Math.abs(dx)) dragging = true;
			else if (Math.abs(dx) > 10) touchTracking = false;
			else return;
		}
		dragY = Math.max(0, dy);
	}
	function dragEnd() {
		if (dragging && dragY > 140) np.open = false;
		dragging = false;
		touchTracking = false;
		dragY = 0;
	}
</script>

<svelte:window onkeydown={onKey} />

{#snippet mode(on: boolean, label: string)}
	<button
		type="button"
		onclick={() => pickVersion(on)}
		aria-pressed={videoSide() === on}
		class="cursor-pointer rounded-full px-4 py-1 text-sm font-medium transition-colors {videoSide() ===
		on
			? 'bg-background text-foreground shadow-sm'
			: 'text-muted-foreground hover:text-foreground'}"
	>
		{label}
	</button>
{/snippet}

<!-- Both layouts: the volume level while the wheel is live, middle left of the picture, on a plate:
     it sits over whatever the picture is, so it needs its own background to stay readable. Theme
     tokens, same primary-on-muted as the volume slider in the player bar. -->
{#snippet volPlate()}
	<div
		transition:fade={{ duration: 120 }}
		class="pointer-events-none absolute left-3 top-1/2 z-10 flex -translate-y-1/2 flex-col items-center gap-2 rounded-full border bg-popover/90 px-2 py-3 text-popover-foreground"
	>
		<HugeiconsIcon
			icon={VolumeHighIcon}
			altIcon={VolumeMute02Icon}
			showAlt={playback.volume === 0}
			class="h-4 w-4"
		/>
		<div class="relative h-24 w-1 overflow-hidden rounded-full bg-muted">
			<div
				class="absolute inset-x-0 bottom-0 rounded-full bg-primary"
				style="height:{playback.volume}%"
			></div>
		</div>
		<!-- Three digits wide at every level, or the plate grows a few px at 100 (#336). -->
		<span class="w-[3ch] text-center text-[10px] tabular-nums">{playback.volume}</span>
	</div>
{/snippet}

<!-- Both layouts: the play/pause button over the picture, and the picture in it. -->
{#snippet picture()}
	<button type="button" onclick={toggle} aria-label={t('a11y.play_pause')} class="block w-full cursor-pointer" data-ctx-button>
		{#if flash}
			<!-- No backdrop-blur: re-blurring the plate on every frame of the scale is what made this
			     stutter on WebKitGTK. Transform and opacity only. -->
			<div
				in:scale={{ start: 0.7, duration: 150, easing: cubicOut }}
				out:scale={{ start: 1.3, duration: 320, easing: cubicOut }}
				class="pointer-events-none absolute inset-0 z-10 flex items-center justify-center"
			>
				<div class="rounded-full bg-black/55 p-3.5 text-white">
					<!-- icon is frozen at mount, so swap via showAlt, not a ternary. -->
					<HugeiconsIcon
						icon={PauseIcon}
						altIcon={PlayIcon}
						showAlt={flash === 'play'}
						class="h-7 w-7"
					/>
				</div>
			</div>
		{/if}
		<!-- The picture is not built here. VideoSurface owns it so it survives this view being
		     closed, and this is where it gets moved to while the view is open. `display: contents`
		     so the wrapper generates no box of its own and the video's `w-full` still resolves
		     against the button. -->
		{#if prefs.nativeVideo}
			<!-- Transparent once the picture is up (+layout paints everything around it), black until
			     then, and black again while the view flies out. -->
			{#if showVideo()}
				<div
					class="aspect-video w-full rounded-2xl inert:bg-black {video.hole ? '' : 'bg-black'}"
					{@attach holeFor}
				></div>
			{/if}
		{:else}
			<!-- Not while theater mode is up: it borrows the picture, and this takes it back when
			     theater closes (the attachment re-runs on the flag). -->
			<div
				class="contents"
				{@attach (box: HTMLElement) => {
					if (ui.theaterOpen) return;
					claimVideo(box);
					return () => parkVideo(box);
				}}
			></div>
		{/if}
		<!-- The artwork, when the video above isn't the picture. In the new layout a new track's cover
		     settles in from a little smaller: the one motion there, and it says the song changed. -->
		{#if !showVideo()}
			{#if stage}
				{#key playback.now?.videoId}
					<div in:scale={{ start: 0.96, duration: 360, easing: cubicOut }} class="relative">
						{@render cover()}
						<!-- A hairline round the edge, so a cover that is mostly the background's colour
						     still has one. A ring, not a shadow: the glow behind it is the depth. -->
						<div
							class="pointer-events-none absolute inset-0 rounded-2xl ring-1 ring-inset ring-foreground/10"
						></div>
					</div>
				{/key}
			{:else}
				{@render cover()}
			{/if}
		{/if}
	</button>
{/snippet}

{#snippet cover()}
	{#if src && attempt < srcs.length}
		<!-- The 120 underneath is the one the player bar already has for this track, so it paints on
		     the frame the track changes. Without it an <img> keeps showing the *previous* track's
		     picture for as long as this one's fetch takes (#77): 720 is a size nothing else in the
		     app asks for, so it is always a cold request. -->
		<img
			{src}
			alt=""
			onerror={imgFailed}
			onload={(e) => isMissingThumb(e) && imgFailed()}
			style={srcs[2] ? `background-image:url(${srcs[2]})` : undefined}
			class="aspect-square w-full rounded-2xl bg-cover object-cover {stage ? '' : 'shadow-2xl'}"
		/>
	{:else}
		<div
			class="flex aspect-square w-full items-center justify-center rounded-2xl bg-muted text-muted-foreground/20"
		>
			<LogoMark class="size-3/4" />
		</div>
	{/if}
{/snippet}

<!-- Both layouts: queue and lyrics as tabs. The new layout makes the column a full-height side of
     the view, a tint of the background rather than a card, so it reads as part of the room and the
     room's colour still comes through. No backdrop-filter: it would re-run on every lyrics frame.
     `relative z-0` there gives the scroller inside its own stacking context: without one, the
     cover's scale-in next door blanks its scrollbar on WebKitGTK while it runs
     (docs/UI-PERFORMANCE.md). -->
{#snippet tabs()}
	<div
		class="flex min-h-0 flex-col {big
			? 'flex-1'
			: `w-full min-h-0 flex-1 ${stage ? 'border-t border-foreground/10 bg-background/55' : ''}`} {stage
			? 'relative z-0'
			: ''}"
		data-np-keep
	>
		<Tabs.Root
			value={np.tab}
			onValueChange={(v) => (np.tab = v as typeof np.tab)}
			class="min-h-0 flex-1 {stage ? 'gap-0' : ''}"
		>
			<div
				class="flex items-center gap-2 {stage ? 'shrink-0 px-4 pt-3' : ''} {big ? 'justify-end' : ''}"
			>
				<!-- Same two glyphs the player bar uses for the queue and lyrics buttons. -->
				<Tabs.List
					variant={stage ? 'line' : 'default'}
					class={big ? 'hidden' : stage ? 'flex-1 justify-start gap-5' : 'flex-1'}
				>
					<Tabs.Trigger value="queue" class={stage ? 'flex-none gap-2 px-0.5' : 'gap-2.5'}>
						<HugeiconsIcon icon={LeftToRightListBulletIcon} class="h-4 w-4" />
						{t('player.queue')}
					</Tabs.Trigger>
					<Tabs.Trigger value="lyrics" class={stage ? 'flex-none gap-2 px-0.5' : 'gap-2.5'}>
						<HugeiconsIcon icon={Mic01Icon} class="h-4 w-4" />
						{t('player.lyrics')}
					</Tabs.Trigger>
					{#if flags.comments && !api.isLocalId(playback.now?.videoId)}
						<Tabs.Trigger value="comments" class={stage ? 'flex-none gap-2 px-0.5' : 'gap-2.5'}>
							<HugeiconsIcon icon={Comment01Icon} class="h-4 w-4" />
							{t('player.comments')}
						</Tabs.Trigger>
					{/if}
				</Tabs.List>
				{#if np.tab === 'lyrics'}
					<button
						type="button"
						onclick={() => (big = !big)}
						class="flex cursor-pointer items-center justify-center text-muted-foreground transition-colors hover:text-foreground {stage
							? 'size-8 rounded-full hover:bg-foreground/10'
							: 'rounded-md p-1.5'}"
						aria-label={big ? t('player.shrink_lyrics') : t('player.enlarge_lyrics')}
						title={big ? t('player.shrink_lyrics') : t('player.enlarge_lyrics')}
					>
						<!-- icon swap via altIcon/showAlt: `icon` is frozen at mount -->
						<HugeiconsIcon
							icon={Maximize01Icon}
							altIcon={Minimize01Icon}
							showAlt={big}
							class="h-4 w-4"
						/>
					</button>
				{/if}
			</div>
			<!-- Only the open tab is mounted: bits-ui keeps inactive content in the DOM, which would
			     leave LyricsView fetching lyrics for every track you never asked to see. -->
			{#if np.tab === 'queue'}
				<Tabs.Content value="queue" class="flex min-h-0 flex-col">
					<QueueList />
				</Tabs.Content>
			{:else if np.tab === 'comments'}
				<Tabs.Content value="comments" class="flex min-h-0 flex-col">
					<CommentsView />
				</Tabs.Content>
			{:else}
				<Tabs.Content value="lyrics" class="flex min-h-0 flex-col">
					<LyricsView expanded={big} />
				</Tabs.Content>
			{/if}
		</Tabs.Root>
	</div>
{/snippet}

<!-- Covers the page but not the sidebar (you navigate away to minimise) and not the player bar,
     which stays in charge of transport and paints above this on the way in and out. So nothing
     here plays, pauses or seeks: the bar right underneath already does.
     z-20 matches the highest a page uses for its own chrome (home's sticky mood chips) and wins the
     tie on DOM order, since <main> is static and its z-indexes land in the same stacking context.
     The player bar and the queue/lyrics panels come later/higher, so they still paint above.
     ponytail: left offsets mirror Sidebar's w-16/lg:w-60 (and its manual collapse), keep in sync
     if those change. -->
<!-- The player bar's chevron, E, Esc (and the new layout's collapse button) are the keyboard
     equivalents of clicking the backdrop, so this stays a plain region rather than a control
     wrapping the whole view. -->
<!-- -bottom-px: at a fractional zoom (110%) the view rounded a pixel short of the player bar and
     the page behind showed through as a line (#661). The bar paints over the extra pixel. -->
<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div
	transition:fly={{ y: '100%', duration: 320, easing: cubicOut }}
	onoutrostart={() => ((settled = false), setHole(null))}
	onintroend={() => (settled = true)}
	bind:this={view}
	onpointerdown={(e) => ((pressedKeep = keeps(e.target)), (releasedKeep = false))}
	onpointerup={(e) => (releasedKeep = keeps(e.target))}
	onclick={onBackdropClick}
	ontouchstart={dragStart}
	ontouchmove={dragMove}
	ontouchend={dragEnd}
	ontouchcancel={dragEnd}
	data-np-view
	class="absolute inset-0 z-40 flex w-full flex-col overflow-hidden inert:bg-background {video.hole
		? ''
		: 'bg-background'} {stage ? '' : 'justify-center px-4 py-4'} {inset}"
	style="padding-top: env(safe-area-inset-top); {dragY || dragging ? `transform: translateY(${dragY}px); transition: none` : ''}"
>
	<!-- The ambient light (Settings > Video): the video's colours spilling into the view around it. Not
	     under theater mode, which covers this view. -->
	{#if prefs.ambient && showVideo() && picBox && !ui.theaterOpen}
		<Ambient box={picBox} />
	{/if}

	{#if stage}
		<!-- === New layout ===
		     The room, lit by the cover. Three layers, none of which repaint with the content over
		     them: the wash (the cover pre-blurred into a small bitmap once per track and stretched, no
		     live filter), a mesh of soft blobs off the cover's colour (painted fills), and a vignette
		     back to the background so the title and the queue read over whatever the cover was.
		     Chromium 4x, 1920x1080, lyrics playing, frames over 20 ms: 1/1/1% with them, 0/0/0%
		     without, 1/0/1% for the original layout's live blur.
		     Not while a video plays. The video fills the view on its own, and on Linux everything
		     around mpv's picture is painted by +layout, so a layer here would cover the picture. -->
		{#if appearance.artworkBackground && !showVideo()}
			{#if room.wash}
				{#key room.wash}
					<!-- Stretched to the view rather than cropped to it: at this blur nobody can see
					     the square has been stretched, and `cover` would throw away a third of its
					     colour. -->
					<div
						transition:fade={{ duration: 700 }}
						style="background-image:url({room.wash});background-size:100% 100%;{room.washVars}"
						class="pointer-events-none absolute inset-0 opacity-[min(0.4,var(--wash-light))] dark:opacity-[min(0.5,var(--wash-dark))]"
					></div>
				{/key}
			{/if}
			<div
				class="pointer-events-none absolute -inset-[15%]"
				style="background-image:{room.mesh}"
			></div>
			<div
				class="pointer-events-none absolute inset-0 bg-[radial-gradient(100%_95%_at_35%_42%,transparent_25%,var(--background)_100%)]"
			></div>
		{/if}

		<!-- The stage: the picture and what's playing. Untabbed there is no column beside it, so it
		     is the whole view. `relative z-0` is a stacking context of its own, so the glow behind
		     the picture (-z-10) stays above the room instead of sinking under it. -->
		{#if !big}
			<section
				class="relative z-0 min-h-0 min-w-0 px-5 pb-3 {landscape
					? 'grid grid-cols-2 grid-rows-[auto_auto_minmax(0,1fr)_auto_auto] gap-x-6'
					: 'flex flex-col'} {tabbed
					? 'max-h-[52%] shrink-0 overflow-y-auto'
					: 'min-h-0 flex-1'}"
				style="padding-left: max(1.25rem, env(safe-area-inset-left)); padding-right: max(1.25rem, env(safe-area-inset-right))"
			>
				<!-- Header: dismiss · where this is playing from · the song's menu. 44pt targets, the
				     label centred so it reads as a title and not a button. -->
				<div
					class="grid h-14 shrink-0 grid-cols-[2.75rem_1fr_2.75rem] items-center gap-2 {landscape
						? 'col-start-2 row-start-1'
						: ''}"
				>
					<button
						type="button"
						onclick={() => (np.open = false)}
						class="flex size-11 cursor-pointer items-center justify-center justify-self-start rounded-full text-foreground/80 transition-opacity active:opacity-60 motion-reduce:transition-none"
						aria-label={t('player.minimize_player')}
						title={t('player.minimize_player')}
					>
						<HugeiconsIcon icon={ArrowDown01Icon} class="h-6 w-6" />
					</button>
					<div class="min-w-0 text-center leading-tight">
						{#if fromSource}
							<p class="text-xs text-muted-foreground">{t('player.playing_from')}</p>
							<p class="truncate text-sm font-semibold">{playback.queue.sourceName}</p>
						{:else}
							<p class="truncate text-sm font-semibold">{t('player.now_playing')}</p>
						{/if}
					</div>
					<div class="justify-self-end">
						{#if currentSong}
							<TrackMenu
								song={currentSong}
								linksOnly
								playlistId={playback.queue.sourceId}
								queueIndex={playback.queue.currentIndex}
								onAdd={() => openAddToPlaylist(currentSong!)}
								triggerClass="flex size-11 cursor-pointer items-center justify-center rounded-full [&_svg]:h-6 [&_svg]:w-6 text-foreground/80 transition-opacity active:opacity-60"
							/>
						{:else}
							<span class="block size-11"></span>
						{/if}
					</div>
				</div>

				<!-- The user's choice, not what is on screen: "Video" stays picked while the picture is
				     still loading, and the artwork stands in until it arrives. -->
				{#if canSwitch()}
					<div class="mb-2 flex shrink-0 justify-center {landscape ? 'col-start-2 row-start-2' : ''}">
						<div class="flex rounded-full bg-foreground/[0.07] p-1" role="group" data-np-keep>
							{@render mode(false, t('player.song'))}
							{@render mode(true, t('player.video'))}
						</div>
					</div>
				{/if}

				<!-- A size container, so the picture can be sized against the space actually left
				     for it (cqw/cqh) instead of guessing at the window's chrome. -->
				<div
					class="flex min-h-0 justify-center [container-type:size] {landscape
						? 'col-start-1 row-span-5 row-start-1 items-center py-3'
						: 'flex-1 items-start'}"
					bind:clientWidth={zoneW}
					bind:clientHeight={zoneH}
				>
					<div
						style="--side:{showVideo() ? VIDEO_SIDE : zoneW > 0 ? `${sidePx}px` : ART_SIDE};width:var(--side)"
						data-np-keep
						data-ctx
					>
						<!-- svelte-ignore a11y_no_static_element_interactions -- wheel is the volume gesture -->
						<div bind:this={picBox} class="relative" onwheel={onWheel}>
							{#if !showVideo()}
								<!-- The light the cover sits in: bigger than it and behind it, so it reads
								     as a spill, where a shadow this size would be re-blurred on every
								     repaint. -->
								<div
									class="pointer-events-none absolute -inset-[14%] -z-10 opacity-60 dark:opacity-75"
									style="background-image:{room.glow}"
								></div>
							{/if}
							{#if volFlash}{@render volPlate()}{/if}
							<!-- Swipe the cover sideways for the next / previous track (the buttons below do
							     the same: the gesture is a shortcut, not the only way). The cover settles
							     a little smaller while paused and springs back on play. -->
							<!-- svelte-ignore a11y_no_static_element_interactions -->
							<div
								ontouchstart={artStart}
								ontouchmove={artMove}
								ontouchend={artEnd}
								ontouchcancel={artEnd}
								class="will-change-transform motion-reduce:!transition-none"
								style="transform: translateX({artDx}px) scale({showVideo() || !playback.paused
									? 1
									: 0.92}); transition: {artSwiping
									? 'none'
									: 'transform 320ms cubic-bezier(0.2, 0.8, 0.2, 1)'}"
							>
								{@render picture()}
							</div>
						</div>

						<!-- A fixed slot for the lyric line, so the title below never moves when a track has none. -->
						<div class="mt-1 h-16 overflow-hidden"><CoverLyric onopen={openLyrics} /></div>


					</div>
				</div>


				<!-- Title and artist sit right above the controls: a long title grows upward (the cover
				     gives way) instead of pushing the controls down. -->
				<div
					class="mx-auto mt-3 flex shrink-0 items-end gap-3 pb-2 {landscape
						? 'col-start-2 row-start-4 w-full'
						: ''}"
					style="width:{landscape || showVideo() || zoneW === 0 ? '100%' : `${sidePx}px`}"
					data-np-keep
				>
					<div class="min-w-0 flex-1 text-center">
						<h1
							class="font-heading text-2xl leading-[1.15] font-bold tracking-tight [overflow-wrap:anywhere]"
							title={playback.now?.title}
						>
							{#if albumId}
								<button
									type="button"
									onclick={() => goto(`/album/${encodeURIComponent(albumId)}`)}
									class="group mx-auto block max-w-full cursor-pointer text-center"
								>
									<span class="line-clamp-2">{playback.now?.title}</span>
								</button>
							{:else}
								<span class="line-clamp-2">{playback.now?.title ?? t('player.not_playing')}</span>
							{/if}
						</h1>
						<ArtistLine
							runs={playback.now?.artistRuns}
							text={playback.now?.artists ?? ''}
							class="mt-0.5 block truncate text-center text-base text-foreground/75"
						/>
					</div>
				</div>

				<!-- Controls, pinned to the bottom with fixed heights: nothing above them (a long title,
				     a track with no lyric) can push them up or down. Icons only, evenly spaced. -->
				<div
					class="mx-auto shrink-0 pb-5 {landscape ? 'col-start-2 row-start-5 w-full' : ''}"
					style="width:{landscape || showVideo() || zoneW === 0 ? '100%' : `${sidePx}px`}"
					data-np-keep
				>
					<!-- Queue, lyrics, [comments], sleep, like: the column count follows what is switched on. -->
					<div
						class="grid h-14 place-items-center"
						style="grid-template-columns: repeat({flags.comments ? 5 : 4}, minmax(0, 1fr))"
					>
						<button
							type="button"
							onclick={() => onQueue?.()}
							class="flex size-11 items-center justify-center rounded-full transition-opacity active:opacity-60 {queueOpen
								? 'text-primary'
								: 'text-foreground/70'}"
							aria-label={t('player.queue')}
							aria-pressed={queueOpen}
						>
							<HugeiconsIcon icon={LeftToRightListBulletIcon} class="h-6 w-6" />
						</button>
						<button
							type="button"
							onclick={() => onLyrics()}
							class="flex size-11 items-center justify-center rounded-full transition-opacity active:opacity-60 {lyricsOpen
								? 'text-primary'
								: 'text-foreground/70'}"
							aria-label={t('player.lyrics')}
							aria-pressed={lyricsOpen}
						>
							<HugeiconsIcon icon={Mic01Icon} class="h-6 w-6" />
						</button>
						{#if flags.comments}
						<button
							type="button"
							onclick={() => onComments?.()}
							disabled={!playback.now || api.isLocalId(playback.now.videoId)}
							class="flex size-11 items-center justify-center rounded-full transition-opacity active:opacity-60 disabled:opacity-40 {commentsOpen
								? 'text-primary'
								: 'text-foreground/70'}"
							aria-label={t('player.comments')}
							aria-pressed={commentsOpen}
						>
							<HugeiconsIcon icon={Comment01Icon} class="h-6 w-6" />
						</button>
						{/if}
						<button
							type="button"
							onclick={() => (sleep.open = true)}
							class="relative flex size-11 items-center justify-center rounded-full transition-opacity active:opacity-60 {sleep
								.status.active
								? 'text-primary'
								: 'text-foreground/70'}"
							aria-label="{t('player.sleep_timer')}: {sleepLabel}"
							aria-pressed={sleep.status.active}
						>
							<HugeiconsIcon icon={AlarmClockIcon} class="h-6 w-6" />
							{#if sleep.status.active}
								<span class="absolute right-2 top-2 size-2 rounded-full bg-primary"></span>
							{/if}
						</button>
						<button
							type="button"
							onclick={toggleLike}
							disabled={!playback.now || local}
							class="flex size-11 items-center justify-center rounded-full transition-opacity active:opacity-60 disabled:opacity-40 {playback.rating ===
							'like'
								? 'text-primary'
								: 'text-foreground/70'}"
							aria-label={t('common.like')}
							aria-pressed={playback.rating === 'like'}
						>
							<span
								class="inline-flex"
								class:animate-heart-pop={justLiked}
								onanimationend={() => (justLiked = false)}
							>
								<HugeiconsIcon
									icon={FavouriteIcon}
									class="h-6 w-6 {playback.rating === 'like' ? 'fill-current' : ''}"
								/>
							</span>
						</button>
					</div>
					<div class="mt-2">
							<div class="flex items-center gap-3 text-xs text-muted-foreground">
								<span class="min-w-[3.5ch] tabular-nums">{fmt(shownPosition)}</span>
								<div class="relative flex flex-1 items-center" style="--pct:{seekPct * 100}%">
									<input
										type="range"
										class="range w-full"
										style="--pct:{seekPct * 100}%"
										min="0"
										max={shownDuration || 0}
										value={shownPosition}
										oninput={(e) => {
											seekDrag = Number((e.target as HTMLInputElement).value) * playback.speed;
										}}
										onchange={(e) => {
											const v = Number((e.target as HTMLInputElement).value) * playback.speed;
											playback.position = v;
											seekDrag = null;
											api.seek(v);
										}}
										aria-label={t('player.seek')}
									/>
								</div>
								<!-- Tap to flip between the length and what is left. -->
								<button
									type="button"
									onclick={() => (showRemaining = !showRemaining)}
									class="min-w-[4.5ch] cursor-pointer text-right tabular-nums"
									aria-label={showRemaining ? t('player.time_total') : t('player.time_remaining')}
								>
									{showRemaining
										? `-${fmt(Math.max(0, shownDuration - shownPosition))}`
										: fmt(shownDuration)}
								</button>
							</div>

					</div>
							<div class="mt-5 flex items-center justify-between">
								<button
									type="button"
									onclick={() => api.toggleShuffle()}
									class="flex size-11 items-center justify-center rounded-full transition-opacity active:opacity-60 {shuffleOn
										? 'text-primary'
										: 'text-foreground/70'}"
									aria-label={t('player.shuffle')}
									aria-pressed={shuffleOn}
								>
									<HugeiconsIcon icon={ShuffleIcon} class="h-6 w-6" />
								</button>
								<button
									type="button"
									onclick={() => api.prevTrack()}
									class="flex size-14 items-center justify-center rounded-full transition-opacity active:opacity-60"
									aria-label={t('player.previous')}
								>
									<HugeiconsIcon icon={PreviousIcon} class="h-8 w-8" />
								</button>
								<button
									type="button"
									onclick={() => api.togglePause()}
									class="flex size-[4.5rem] items-center justify-center rounded-full bg-primary text-primary-foreground shadow-lg transition-opacity active:opacity-80"
									aria-label={playback.paused ? t('player.play') : t('player.pause')}
								>
									<HugeiconsIcon
										icon={PauseIcon}
										altIcon={PlayIcon}
										showAlt={playback.paused}
										class="h-9 w-9"
									/>
								</button>
								<button
									type="button"
									onclick={() => api.nextTrack()}
									class="flex size-14 items-center justify-center rounded-full transition-opacity active:opacity-60"
									aria-label={t('player.next')}
								>
									<HugeiconsIcon icon={NextIcon} class="h-8 w-8" />
								</button>
								<button
									type="button"
									onclick={cycleRepeat}
									class="flex size-11 items-center justify-center rounded-full transition-opacity active:opacity-60 {repeat !==
									'off'
										? 'text-primary'
										: 'text-foreground/70'}"
									aria-label={t('player.repeat_state', {
										state:
											repeat === 'off'
												? t('player.repeat_off')
												: repeat === 'one'
													? t('player.repeat_one')
													: t('player.repeat_all')
									})}
									aria-pressed={repeat !== 'off'}
								>
									<HugeiconsIcon
										icon={RepeatIcon}
										altIcon={RepeatOne01Icon}
										showAlt={repeat === 'one'}
										class="h-6 w-6"
									/>
								</button>
							</div>

				</div>
			</section>
		{/if}
		{#if tabbed}{@render tabs()}{/if}
	{:else}
		<!-- === Original layout ===
		     The artwork itself, blurred to a wash, is the background: same trick as HomeHero, and it
		     needs no colour extraction (which a remote image would taint the canvas for anyway). The
		     120px variant is the one the player bar has already loaded for this track, so this costs
		     no request and nothing new to decode.
		     Two opacities because the wash sits on opposite grounds: over white it has to stay pale
		     enough for dark text, over near-black it can carry more colour before muted-foreground
		     stops reading. Turn them up together if it's too subtle.

		     Not while a video is playing. WebKitGTK re-runs this 40px blur for the damaged region on
		     every video frame, and the damaged region is the video, so the cost grows with the window.
		     Measured 2026-08-20 on a 1100px box, 720p30: with the wash 13 fps of video and 74ms UI
		     frames, without it 30 fps and 17ms. Layer promotion does not help (will-change,
		     translateZ(0) and contain:paint all measured as noise), and the cost tracks the blur
		     radius rather than the image. A video fills the view on its own, so there is nothing to
		     replace it with. -->
		{#if appearance.artworkBackground && !showVideo() && srcs[2] && !bgFailed}
			<img
				src={srcs[2]}
				alt=""
				onerror={() => (bgFailed = true)}
				class="pointer-events-none absolute inset-0 h-full w-full art-wash scale-110 object-cover opacity-30 blur-2xl dark:opacity-40"
			/>
		{/if}

		<!-- Capped and centred, so a wide window doesn't park the artwork in the middle of an empty
		     half with the tabs glued to the right edge. --art is the artwork's side: whichever is
		     smaller of the column's width and the height left over once the titlebar, the player bar
		     and this padding have had theirs, at 75% so the square doesn't dominate the view.
		     ponytail: 11rem is those three measured, not computed. The 0.75 leaves it plenty of
		     slack now, so only a much taller player bar would need it raised.

		     A video gets its own budget, and a wider cap to spend it in. 16:9 in the square's width
		     leaves half the height empty, so --vid is the width that spends the same leftover height
		     instead: height * 16 / 9, capped by the column (max-width can only shrink `w-full`). The
		     80rem cap exists to stop a square drifting into an empty half, which a video this wide
		     never does. -->
		<div
			class="relative flex w-full gap-6 xl:gap-10 {showVideo() ? 'max-w-[100rem]' : 'max-w-[80rem]'}"
			style="--art:calc(min(100%,100vh - 11rem) * 0.75); --vid:calc((100vh - 11rem) * 0.85 * 16 / 9)"
		>
			{#if !big}
				<!-- Centred against the full height of the column on the right. Below md there isn't
				     room for both columns, and the queue wins. Untabbed there is no second column, so
				     the artwork is the whole view at every width. -->
				<div
					class="flex min-w-0 flex-1 items-center justify-center"
				>
					<!-- A div, not a button: the video-mode toggle has to be a sibling of the play/pause
					     button rather than nested inside it (nested buttons are invalid HTML and the
					     inner one never reliably gets the click). -->
					<div
						bind:this={picBox}
						class="relative w-full {showVideo() ? 'max-w-[var(--vid)]' : 'max-w-[var(--art)]'}"
						onwheel={onWheel}
						data-np-keep
						data-ctx
					>
						{#if volFlash}{@render volPlate()}{/if}
						{@render picture()}
						{#if currentSong}
							<TrackMenu
								song={currentSong}
								linksOnly
								playlistId={playback.queue.sourceId}
								queueIndex={playback.queue.currentIndex}
								onAdd={() => openAddToPlaylist(currentSong!)}
								triggerClass="hidden"
							/>
						{/if}
						<!-- On plates, since they sit over whatever frame happens to be showing. -->
						<div class="absolute right-3 top-3 z-10 flex gap-1.5">
							{#if canSwitch()}
								<!-- Both directions, or there is no way back to the video. -->
								<button
									type="button"
									onclick={() => pickVersion(!videoSide())}
									aria-label={showVideo() ? t('a11y.show_artwork') : t('a11y.show_video')}
									class="cursor-pointer rounded-md bg-black/40 p-1.5 text-white/70 transition-colors hover:text-white"
								>
									<!-- icon swap via altIcon/showAlt: `icon` is frozen at mount -->
									<HugeiconsIcon
										icon={Video01Icon}
										altIcon={VideoOffIcon}
										showAlt={showVideo()}
										class="h-4 w-4"
									/>
								</button>
							{/if}
							{#if showVideo()}
								<!-- Opens theater straight into cinema, like the new layout's button. -->
								<button
									type="button"
									onclick={() => {
										video.cinema = true;
										ui.theaterOpen = true;
									}}
									aria-label={t('player.fullscreen_video')}
									title="{t('player.fullscreen_video')} (F)"
									class="cursor-pointer rounded-md bg-black/40 p-1.5 text-white/70 transition-colors hover:text-white"
								>
									<HugeiconsIcon icon={FullScreenIcon} class="h-4 w-4" />
								</button>
							{/if}
						</div>
					</div>
				</div>
			{/if}
			{#if tabbed}{@render tabs()}{/if}
		</div>
	{/if}
</div>
