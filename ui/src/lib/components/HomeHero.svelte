<script lang="ts">
	import { goto } from '$app/navigation';
	import { parallax } from '$lib/gestures';
	import { HugeiconsIcon } from '@hugeicons/svelte';
	import { HistoryIcon, Search01Icon } from '@hugeicons/core-free-icons';
	import SearchSuggest from '$lib/components/SearchSuggest.svelte';
	import { auth, personal, playback } from '$lib/player.svelte';
	import { thumb } from '$lib/thumb';
	import { t, type TranslationKey } from '$lib/i18n.svelte';

	// Fixed at mount — a greeting that flips mid-session is uncanny.
	const hour = new Date().getHours();
	const daypartKey: TranslationKey =
		hour < 5
			? 'home.good_night'
			: hour < 12
				? 'home.good_morning'
				: hour < 18
					? 'home.good_afternoon'
					: 'home.good_evening';
	const daypart = $derived(t(daypartKey));

	let searchQuery = $state('');

	function goSearch() {
		if (!searchQuery.trim()) return;
		goto(`/search?${new URLSearchParams({ q: searchQuery }).toString()}`);
	}

	// Google's CDN doesn't serve every rewritten size, so a 404'd backdrop must degrade to nothing
	// rendered, never a broken-image glyph. Re-arm whenever the track changes, mirroring MediaCard.
	let artFailed = $state(false);
	$effect(() => {
		playback.now?.thumbnail; // re-arm when the track changes
		artFailed = false;
	});

</script>

<header class="relative">
	<!-- Full-bleed wash under the status bar: pulls up against main's safe-area padding so the
	     backdrop reaches the top edge while greeting/search stay inset. -->
	<div
		class="art-wash pointer-events-none absolute inset-x-0 -z-10 overflow-hidden"
		{@attach parallax()}
		style="top: calc(-1 * env(safe-area-inset-top)); height: calc(30rem + env(safe-area-inset-top))"
		aria-hidden="true"
	>
		{#if personal.home.backdrop && playback.now?.thumbnail && !artFailed}
			<!-- 96px, not display size: blur-2xl is a 40px blur, so every detail above a handful of
			     pixels is thrown away anyway. The old 1200px source decoded to 5.7 MiB for this, and
			     re-decoded on every track change. -->
			<img
				src={thumb(playback.now.thumbnail, 544)}
				alt=""
				class="absolute inset-0 h-full w-full scale-110 object-cover opacity-70 blur-md"
				onerror={() => (artFailed = true)}
			/>
		{:else}
			<!-- Nothing playing, or the artwork switched off in Edit home: an accent wash keeps it a
			     header rather than a bare greeting. Inline style so it can't be lost to a stale dev
			     stylesheet, and it rides --primary so every preset theme gets its own. -->
			<div
				class="absolute inset-0 opacity-[0.2]"
				style="background:radial-gradient(90% 75% at 10% 0%, var(--primary) 0%, transparent 70%)"
			></div>
		{/if}
		<!-- Ends on the page's own background exactly at the canvas's bottom edge, so there is no seam. -->
		<div
			class="absolute inset-0 bg-gradient-to-b from-background/25 via-background/70 to-background"
		></div>
		<div
			class="absolute inset-0 bg-gradient-to-r from-background/60 via-background/15 to-transparent"
		></div>
	</div>

	<div class="flex flex-col gap-4 px-4 pb-3 pt-4 short:flex-row short:items-center short:gap-3 short:pb-2 short:pt-2">
		<div class="flex items-center justify-between gap-3 short:contents">
			<div class="flex min-w-0 items-center gap-3 short:order-1 short:max-w-[40%]">
				{#if auth.account?.signedIn && auth.account.thumbnail}
					<img
						src={thumb(auth.account.thumbnail, 128)}
						alt=""
						style="width:2.5rem;height:2.5rem;max-width:none"
						class="shrink-0 rounded-full object-cover shadow-md short:size-8!"
					/>
				{/if}
				<h1 class="truncate font-heading text-2xl font-bold tracking-tight drop-shadow-sm short:text-xl">
					{daypart}{auth.account?.name ? `, ${auth.account.name.split(' ')[0]}` : ''}
				</h1>
			</div>
			<button
				onclick={() => goto('/history')}
				title={t('nav.history')}
				aria-label={t('nav.history')}
				class="flex h-10 w-10 shrink-0 cursor-pointer items-center justify-center rounded-full border border-border text-muted-foreground transition-colors active:bg-muted short:order-3 short:h-9 short:w-9"
			>
				<HugeiconsIcon icon={HistoryIcon} class="h-5 w-5" />
			</button>
		</div>
		<form class="relative w-full short:order-2 short:flex-1" onsubmit={(e) => { e.preventDefault(); goSearch(); }}>
			<HugeiconsIcon
				icon={Search01Icon}
				class="pointer-events-none absolute left-3.5 top-1/2 z-10 h-4 w-4 -translate-y-1/2 text-muted-foreground"
			/>
			<SearchSuggest
				bind:value={searchQuery}
				placeholder={t('common.search')}
				inputClass="h-11 rounded-full pl-10 short:h-9"
				panelClass="left-0 right-0 w-auto"
			/>
		</form>
	</div>
</header>
