<script lang="ts" module>
	export type PlayerSheetTab = 'queue' | 'lyrics' | 'comments';
</script>

<script lang="ts">
	// Unified queue / lyrics / comments sheet over Now Playing: one chrome, three tabs, drag to dismiss.
	import { flags } from '$lib/flags.svelte';
	import { fade, fly } from 'svelte/transition';
	import { cubicOut } from 'svelte/easing';
	import { HugeiconsIcon } from '@hugeicons/svelte';
	import {
		Cancel01Icon,
		Comment01Icon,
		Mic01Icon,
		LeftToRightListBulletIcon
	} from '@hugeicons/core-free-icons';
	import QueueList from './QueueList.svelte';
	import LyricsView from './LyricsView.svelte';
	import CommentsView from './CommentsView.svelte';
	import * as api from '$lib/api';
	import { playback } from '$lib/player.svelte';
	import { t } from '$lib/i18n.svelte';

	let {
		tab = 'queue' as PlayerSheetTab,
		onTab,
		onClose
	}: {
		tab?: PlayerSheetTab;
		onTab?: (tab: PlayerSheetTab) => void;
		onClose: () => void;
	} = $props();

	const local = $derived(!!playback.now && api.isLocalId(playback.now.videoId));
	const tabs = $derived(
		(
			[
				{ id: 'queue' as const, label: t('player.queue'), icon: LeftToRightListBulletIcon },
				{ id: 'lyrics' as const, label: t('player.lyrics'), icon: Mic01Icon },
				...(local || !flags.comments
					? []
					: [{ id: 'comments' as const, label: t('player.comments'), icon: Comment01Icon }])
			] as const
		)
	);

	let sheetEl = $state<HTMLElement | null>(null);
	let dragY = $state(0);
	let dragging = $state(false);
	let startY = 0;

	function onHandlePointerDown(e: PointerEvent) {
		dragging = true;
		startY = e.clientY;
		dragY = 0;
		(e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
	}
	function onHandlePointerMove(e: PointerEvent) {
		if (!dragging) return;
		dragY = Math.max(0, e.clientY - startY);
	}
	function onHandlePointerUp() {
		if (!dragging) return;
		dragging = false;
		if (dragY > 120) onClose();
		else dragY = 0;
	}
</script>

<button
	class="absolute inset-0 z-[45] cursor-default bg-black/50"
	onclick={onClose}
	aria-label={t('common.close')}
	transition:fade={{ duration: 150 }}
></button>

<aside
	bind:this={sheetEl}
	data-side-panel
	data-player-sheet
	transition:fly={{ y: 48, duration: 240, easing: cubicOut }}
	class="absolute inset-x-0 bottom-0 top-0 z-[46] flex flex-col bg-card"
	style="padding-left: env(safe-area-inset-left); padding-right: env(safe-area-inset-right); transform: translateY({dragY}px); transition: {dragging ? 'none' : 'transform 200ms ease-out'}"
>
	<!-- Drag handle -->
	<div
		class="flex shrink-0 touch-none flex-col items-center"
		style="padding-top: env(safe-area-inset-top)"
		onpointerdown={onHandlePointerDown}
		onpointermove={onHandlePointerMove}
		onpointerup={onHandlePointerUp}
		onpointercancel={onHandlePointerUp}
		role="presentation"
	>
		<span class="mb-1 h-3 short:h-1" aria-hidden="true"></span>
	</div>

	<header class="flex shrink-0 items-center gap-1 border-b px-4 pb-2 short:pb-1">
		<nav class="flex min-w-0 flex-1 gap-0.5 short:mx-auto short:max-w-md" aria-label={t('player.queue')}>
			{#each tabs as tb (tb.id)}
				<button
					type="button"
					onclick={() => onTab?.(tb.id)}
					aria-current={tab === tb.id}
					class="flex min-h-10 flex-1 flex-col items-center justify-center gap-0.5 rounded-xl px-1 text-[10px] font-medium transition-colors short:min-h-11 short:flex-row short:gap-2 short:text-xs {tab ===
					tb.id
						? 'text-primary'
						: 'text-muted-foreground'}"
				>
					<HugeiconsIcon icon={tb.icon} class="h-5 w-5" />
					{tb.label}
				</button>
			{/each}
		</nav>
		<button
			type="button"
			onclick={onClose}
			class="flex size-10 shrink-0 items-center justify-center rounded-full text-muted-foreground active:bg-foreground/10"
			aria-label={t('common.close')}
		>
			<HugeiconsIcon icon={Cancel01Icon} class="h-5 w-5" />
		</button>
	</header>

	<div
		class="min-h-0 w-full flex-1 overflow-y-auto overscroll-contain short:mx-auto short:max-w-3xl [-webkit-overflow-scrolling:touch] [mask-image:linear-gradient(to_bottom,#000_calc(100%-1.5rem),transparent)]"
	>
		{#if tab === 'queue'}
			<QueueList />
		{:else if tab === 'lyrics'}
			<div class="flex h-full min-h-[50vh] flex-col">
				<LyricsView />
			</div>
		{:else}
			<CommentsView />
		{/if}
	</div>
</aside>
