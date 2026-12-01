<script lang="ts">
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { HugeiconsIcon } from '@hugeicons/svelte';
	import {
		Home01Icon,
		Search01Icon,
		LibraryIcon,
		Chart02Icon,
		Settings01Icon
	} from '@hugeicons/core-free-icons';
	import { ui } from '$lib/player.svelte';
	import { t } from '$lib/i18n.svelte';

	const tabs = $derived([
		{ href: '/', label: t('nav.home'), icon: Home01Icon },
		{ href: '/search', label: t('nav.search'), icon: Search01Icon },
		{ href: '/library', label: t('nav.library'), icon: LibraryIcon },
		{ href: '/stats', label: t('nav.stats'), icon: Chart02Icon }
	]);

	// A tab is always selected. The four tab roots select themselves; a page pushed on top of one
	// (album, artist, playlist, history…) keeps the tab you came from lit, and Home is the default.
	// While the Settings overlay is up it is the selected tab and the page under it is not.
	const matches = (href: string, path: string) =>
		href === '/' ? path === '/' : path.startsWith(href);
	let lastTab = $state('/');
	$effect(() => {
		const hit = tabs.find((tb) => matches(tb.href, page.url.pathname));
		if (hit) lastTab = hit.href;
	});
	const isActive = (href: string) => {
		if (ui.settingsOpen) return false;
		const onRoot = tabs.some((tb) => matches(tb.href, page.url.pathname));
		return onRoot ? matches(href, page.url.pathname) : href === lastTab;
	};

	async function onSearchTab(e: MouseEvent) {
		if (!isActive('/search') || e.button !== 0 || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey)
			return;
		e.preventDefault();
		await goto(page.url, { keepFocus: true, replaceState: true });
		const input = document.querySelector<HTMLInputElement>('#search-form input');
		input?.focus();
		input?.select();
	}
</script>

<nav
	data-mobile-tabbar
	class="pointer-events-auto fixed inset-x-0 bottom-0 z-[80] flex items-stretch border-t border-border/50 bg-card"
	style="padding-bottom: max(0.15rem, env(safe-area-inset-bottom)); padding-left: env(safe-area-inset-left); padding-right: env(safe-area-inset-right)"
	aria-label={t('nav.home')}
>
	{#each tabs as tab (tab.href)}
		<a
			href={tab.href}
			onclick={(e) => {
				ui.settingsOpen = false;
				if (tab.href === '/search') return onSearchTab(e);
			}}
			data-nav-item
			data-nav-active={isActive(tab.href) ? '' : undefined}
			class="flex min-h-[var(--tabbar-h)] flex-1 flex-col items-center justify-center gap-0.5 px-1 pt-2.5 text-[10px] font-medium transition-colors short:flex-row short:gap-1.5 short:pt-0 short:text-xs {isActive(
				tab.href
			)
				? 'text-primary'
				: 'text-muted-foreground'}"
		>
			<HugeiconsIcon icon={tab.icon} class="h-5 w-5" strokeWidth={isActive(tab.href) ? 2.2 : 1.8} />
			<span class="truncate">{tab.label}</span>
		</a>
	{/each}
	<button
		type="button"
		onclick={() => (ui.settingsOpen = true)}
		class="flex min-h-[var(--tabbar-h)] flex-1 flex-col items-center justify-center gap-0.5 px-1 pt-2.5 text-[10px] font-medium transition-colors short:flex-row short:gap-1.5 short:pt-0 short:text-xs {ui.settingsOpen
			? 'text-primary'
			: 'text-muted-foreground'}"
		aria-label={t('nav.settings')}
		aria-pressed={ui.settingsOpen}
	>
		<HugeiconsIcon icon={Settings01Icon} class="h-5 w-5" strokeWidth={1.8} />
		<span class="truncate">{t('nav.settings')}</span>
	</button>
</nav>
