<script lang="ts">
	// Compact mobile mini-player: art + title, play/pause, next. Tap opens Now Playing.
	import { HugeiconsIcon } from '@hugeicons/svelte';
	import { NextIcon, PlayIcon, PauseIcon } from '@hugeicons/core-free-icons';
	import LogoMark from './LogoMark.svelte';
	import { fade } from 'svelte/transition';
	import { Button } from '$lib/components/ui/button';
	import * as api from '$lib/api';
	import { np, playback } from '$lib/player.svelte';
	import { thumb } from '$lib/thumb';
	import { appearance } from '$lib/theme.svelte';
	import ArtistLine from './ArtistLine.svelte';
	import Marquee from './Marquee.svelte';
	import { t } from '$lib/i18n.svelte';

	let {
		onToggleQueue: _onToggleQueue,
		queueOpen: _queueOpen,
		onToggleLyrics: _onToggleLyrics,
		lyricsOpen: _lyricsOpen,
		onToggleComments: _onToggleComments,
		commentsOpen: _commentsOpen
	}: {
		onToggleQueue: () => void;
		queueOpen: boolean;
		onToggleLyrics: () => void;
		lyricsOpen: boolean;
		onToggleComments: () => void;
		commentsOpen: boolean;
	} = $props();

	const seekPct = $derived(
		playback.duration > 0
			? Math.min(1, Math.max(0, playback.position / playback.duration))
			: 0
	);

	const isControl = (t: EventTarget | null) =>
		!!(t as HTMLElement | null)?.closest?.('button, a, input, [role="button"]');

	let pressedControl = false;

	// Gestures, as on a native mini player: drag up opens the full player (the bar follows the finger),
	// swipe sideways for the next / previous track. A drag is decided in the first few points: mostly
	// vertical is the open gesture, mostly horizontal the skip, anything under 10px is still a tap.
	let dragX = $state(0);
	let dragY = $state(0);
	let touching = $state(false);
	let touch0: { x: number; y: number } | null = null;
	let axis: 'x' | 'y' | null = null;
	let swipedAt = 0;
	function tStart(e: TouchEvent) {
		if (e.touches.length !== 1 || isControl(e.target)) return;
		touch0 = { x: e.touches[0].clientX, y: e.touches[0].clientY };
		axis = null;
	}
	function tMove(e: TouchEvent) {
		if (!touch0) return;
		const dx = e.touches[0].clientX - touch0.x;
		const dy = e.touches[0].clientY - touch0.y;
		if (!axis) {
			if (Math.hypot(dx, dy) < 10) return;
			axis = Math.abs(dy) > Math.abs(dx) ? 'y' : 'x';
			touching = true;
		}
		if (axis === 'y') dragY = Math.min(0, dy);
		else dragX = dx * 0.6;
	}
	function tEnd() {
		if (!touch0) return;
		if (axis === 'y' && dragY < -40) np.open = true;
		else if (axis === 'x' && Math.abs(dragX) > 56) {
			if (dragX < 0) api.nextTrack();
			else api.prevTrack();
		}
		if (axis) swipedAt = Date.now();
		touch0 = null;
		axis = null;
		touching = false;
		dragX = 0;
		dragY = 0;
	}

	function onBarClick(e: MouseEvent) {
		if (Date.now() - swipedAt < 400) return; // the release of a drag is not a tap
		if (!appearance.emptyClickTogglesPlayer || pressedControl || isControl(e.target)) return;
		np.open = true;
	}
</script>

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions, a11y_no_noninteractive_element_interactions -->
<footer
	data-player-bar
	data-playing={playback.paused ? 'false' : 'true'}
	onpointerdown={(e) => (pressedControl = isControl(e.target))}
	onclick={onBarClick}
	ontouchstart={tStart}
	ontouchmove={tMove}
	ontouchend={tEnd}
	ontouchcancel={tEnd}
	class="relative flex w-full items-center gap-3 overflow-hidden border-t border-border/50 bg-card px-3 py-2 short:py-1"
	style="padding-left: max(0.75rem, env(safe-area-inset-left)); padding-right: max(0.75rem, env(safe-area-inset-right)); transform: translate3d({dragX}px, {dragY}px, 0); transition: {touching
		? 'none'
		: 'transform 260ms cubic-bezier(0.2, 0.8, 0.2, 1)'}"
>
	<!-- Progress strip -->
	<div
		class="pointer-events-none absolute inset-x-0 top-0 h-0.5 bg-foreground/10"
		aria-hidden="true"
	>
		<div class="h-full bg-primary transition-[width] duration-200" style="width:{seekPct * 100}%"></div>
	</div>

	<div class="flex min-w-0 flex-1 items-center gap-3" data-ctx>
		{#key playback.now?.videoId}
			{#if playback.now?.thumbnail}
				<img
					data-player-art
					src={thumb(playback.now.thumbnail, 120)}
					alt=""
					style="max-width:none"
					class="h-12 w-12 shrink-0 rounded-lg object-cover short:h-9 short:w-9"
					in:fade={{ duration: 250 }}
				/>
			{:else}
				<div
					data-player-art
					class="flex h-12 w-12 shrink-0 items-center justify-center rounded-lg bg-muted text-muted-foreground/20 short:h-9 short:w-9"
				>
					<LogoMark class="size-3/4" />
				</div>
			{/if}
		{/key}
		<div class="min-w-0 flex-1">
			<Marquee text={playback.now?.title ?? t('player.not_playing')} class="text-sm font-semibold" />
			<ArtistLine
				runs={playback.now?.artistRuns}
				text={playback.now?.artists ?? ''}
				marquee
				class="block max-w-full text-xs text-muted-foreground"
			/>
		</div>
	</div>

	<div class="flex shrink-0 items-center gap-0.5">
		<Button
			variant="ghost"
			size="icon"
			data-play-button
			class="size-12 rounded-full short:size-11"
			onclick={(e) => {
				e.stopPropagation();
				api.togglePause();
			}}
			aria-label={playback.paused ? t('player.play') : t('player.pause')}
		>
			<HugeiconsIcon
				icon={PauseIcon}
				altIcon={PlayIcon}
				showAlt={playback.paused}
				class="size-6"
			/>
		</Button>
		<Button
			variant="ghost"
			size="icon"
			class="size-12 rounded-full text-foreground/80 short:size-11"
			onclick={(e) => {
				e.stopPropagation();
				api.nextTrack();
			}}
			aria-label={t('player.next')}
		>
			<HugeiconsIcon icon={NextIcon} class="size-6" />
		</Button>
	</div>
</footer>
