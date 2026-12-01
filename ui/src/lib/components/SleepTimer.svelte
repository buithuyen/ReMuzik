<script lang="ts" module>
	import * as api from '$lib/api';

	// One timer for the app: the button on Now Playing and the sheet it opens share this.
	export const sleep = $state<{ open: boolean; status: api.SleepTimerStatus }>({
		open: false,
		status: { active: false, endsAt: null, endOfTrack: false }
	});
	let started = false;
	/** Read the current state once and then follow the backend's `sleep-timer` events. */
	export function initSleepTimer() {
		if (started) return;
		started = true;
		api.getSleepTimer().then((s) => (sleep.status = s)).catch(() => {});
		api.onSleepTimer((s) => (sleep.status = s)).catch(() => {});
	}
</script>

<script lang="ts">
	import { fade, fly } from 'svelte/transition';
	import { cubicOut } from 'svelte/easing';
	import { HugeiconsIcon } from '@hugeicons/svelte';
	import { AlarmClockIcon, Tick02Icon } from '@hugeicons/core-free-icons';
	import { toast } from '$lib/player.svelte';
	import { t } from '$lib/i18n.svelte';

	initSleepTimer();

	let now = $state(Date.now());
	$effect(() => {
		if (!sleep.open || !sleep.status.active) return;
		const id = setInterval(() => (now = Date.now()), 1000);
		return () => clearInterval(id);
	});

	const remaining = $derived.by(() => {
		const ends = sleep.status.endsAt;
		if (!sleep.status.active || ends == null) return '';
		const secs = Math.max(0, Math.round((ends - now) / 1000));
		const h = Math.floor(secs / 3600);
		const m = Math.floor((secs % 3600) / 60);
		const s = secs % 60;
		const pad = (n: number) => String(n).padStart(2, '0');
		return h > 0 ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`;
	});

	const options = $derived([
		{ label: t('player.sleep_minutes', { count: 15 }), minutes: 15 },
		{ label: t('player.sleep_minutes', { count: 30 }), minutes: 30 },
		{ label: t('player.sleep_minutes', { count: 45 }), minutes: 45 },
		{ label: t('player.sleep_hour'), minutes: 60 },
		{ label: t('player.sleep_minutes', { count: 90 }), minutes: 90 },
		{ label: t('player.sleep_end_of_track'), endOfTrack: true }
	]);

	async function pick(o: { minutes?: number; endOfTrack?: boolean }) {
		try {
			sleep.status = await api.setSleepTimer(o.minutes, o.endOfTrack);
			sleep.open = false;
		} catch (e) {
			toast.error(String(e));
		}
	}
	async function turnOff() {
		try {
			sleep.status = await api.setSleepTimer();
			sleep.open = false;
		} catch (e) {
			toast.error(String(e));
		}
	}
	const isCurrent = (o: { minutes?: number; endOfTrack?: boolean }) =>
		sleep.status.active && (o.endOfTrack ? sleep.status.endOfTrack : false);
</script>

{#if sleep.open}
	<button
		type="button"
		class="fixed inset-0 z-[90] cursor-default bg-black/50"
		aria-label={t('common.close')}
		onclick={() => (sleep.open = false)}
		transition:fade={{ duration: 150 }}
	></button>
	<div
		role="dialog"
		aria-label={t('player.sleep_timer')}
		class="fixed inset-x-0 bottom-0 z-[91] rounded-t-3xl border-t bg-card px-4 pt-5 text-card-foreground shadow-2xl"
		style="padding-bottom: max(1.25rem, env(safe-area-inset-bottom))"
		transition:fly={{ y: 80, duration: 240, easing: cubicOut }}
	>
		<div class="flex items-center gap-3 px-1">
			<div class="flex size-10 items-center justify-center rounded-full bg-primary/15 text-primary">
				<HugeiconsIcon icon={AlarmClockIcon} class="h-5 w-5" />
			</div>
			<div class="min-w-0 flex-1">
				<h2 class="font-heading text-lg font-semibold">{t('player.sleep_timer')}</h2>
				<p class="text-xs text-muted-foreground">
					{#if sleep.status.active}
						{sleep.status.endOfTrack
							? t('player.sleep_end_remaining')
							: t('player.sleep_remaining', { time: remaining })}
					{:else}
						{t('player.sleep_timer_hint')}
					{/if}
				</p>
			</div>
		</div>
		<div class="mt-4 flex flex-col">
			{#each options as o (o.label)}
				<button
					type="button"
					onclick={() => pick(o)}
					class="flex min-h-12 items-center justify-between rounded-xl px-3 text-left text-base active:bg-foreground/10"
				>
					<span>{o.label}</span>
					{#if isCurrent(o)}<HugeiconsIcon icon={Tick02Icon} class="h-5 w-5 text-primary" />{/if}
				</button>
			{/each}
			{#if sleep.status.active}
				<button
					type="button"
					onclick={turnOff}
					class="mt-2 flex min-h-12 items-center rounded-xl px-3 text-left text-base font-medium text-destructive active:bg-foreground/10"
				>
					{t('player.sleep_off')}
				</button>
			{/if}
		</div>
	</div>
{/if}
