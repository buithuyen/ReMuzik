<script lang="ts">
	import { onMount } from 'svelte';
	import { t } from '$lib/i18n.svelte';

	// Boot splash: background alone first, then the disc and its play icon (the play icon turns one full
	// revolution), then the bars fade in one after another clockwise from 0°, then the rainbow flows.
	let {
		ondone
	}: {
		ondone?: () => void;
	} = $props();

	const RAINBOW = [
		'#FF3B3B',
		'#FF8A1F',
		'#FFD21F',
		'#25D366',
		'#2F7BFF',
		'#5B3BFF',
		'#A63BFF'
	] as const;
	const LENGTHS = [232, 202, 172, 202] as const;
	const BARS_AT = 1.45;
	const BARS = Array.from({ length: 24 }, (_, i) => ({
		deg: i * 15,
		y2: LENGTHS[i % 4],
		color: RAINBOW[Math.floor((i / 24) * RAINBOW.length) % RAINBOW.length],
		// Bars start once the play icon has finished turning (~1.45s), then sweep clockwise from 0°.
		delay: BARS_AT + i * 0.04,
		flowDelay: -(i / 24) * 6
	}));

	let phase = $state<'intro' | 'spin' | 'out'>('intro');
	let visible = $state(true);

	onMount(() => {
		const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
		if (reduce) {
			phase = 'spin';
			const t1 = setTimeout(() => {
				phase = 'out';
				const t2 = setTimeout(() => {
					visible = false;
					ondone?.();
				}, 280);
				return () => clearTimeout(t2);
			}, 500);
			return () => clearTimeout(t1);
		}

		// Last bar: 1.45 + 23*0.04 ≈ 2.37s, plus its 0.45s fade ≈ 2.85s; flow, then dismiss.
		const toSpin = setTimeout(() => (phase = 'spin'), 2900);
		const toOut = setTimeout(() => (phase = 'out'), 4200);
		const toDone = setTimeout(() => {
			visible = false;
			ondone?.();
		}, 4600);
		return () => {
			clearTimeout(toSpin);
			clearTimeout(toOut);
			clearTimeout(toDone);
		};
	});
</script>

{#if visible}
	<div
		class="splash"
		class:out={phase === 'out'}
		role="status"
		aria-label={t('common.loading')}
		aria-live="polite"
	>
		<svg class="mark" viewBox="0 0 1024 1024" aria-hidden="true">
			<g transform="translate(512 512) scale(1.25) translate(-512 -512)">
				<g class="rays">
					{#each BARS as bar (bar.deg)}
						<line
							class="bar"
							x1="512"
							y1="277"
							x2="512"
							y2={bar.y2}
							transform="rotate({bar.deg} 512 512)"
							style="--bar-delay: {bar.delay}s; --flow-delay: {bar.flowDelay}s; --bar-color: {bar.color}"
						/>
					{/each}
				</g>
				<g class="core">
					<circle class="disc" cx="512" cy="512" r="185" />
					<path class="play" d="M466 424 L466 600 L617 512 Z" stroke-linejoin="round" />
				</g>
			</g>
		</svg>
	</div>
{/if}

<style>
	.splash {
		position: fixed;
		inset: 0;
		z-index: 200;
		display: grid;
		place-items: center;
		pointer-events: none;
		background: radial-gradient(circle at 50% 50%, #6b0a2a 0%, #1a0309 78%);
		opacity: 1;
		transition: opacity 0.4s ease;
	}
	.splash.out {
		opacity: 0;
	}

	.mark {
		width: min(42vmin, 280px);
		height: min(42vmin, 280px);
		overflow: visible;
	}

	.disc {
		fill: #ff4545;
	}
	.play {
		fill: #fff;
		stroke: #fff;
		stroke-width: 20;
	}

	.core {
		opacity: 0;
		transform-origin: 512px 512px;
		/* After a beat of background alone. */
		animation: core-in 0.5s cubic-bezier(0.22, 1, 0.36, 1) 0.4s forwards;
	}
	/* One full turn about the triangle's own centre (its centroid, so it doesn't wobble). */
	.play {
		transform-origin: 516px 512px;
		animation: play-spin 0.95s cubic-bezier(0.45, 0, 0.2, 1) 0.45s both;
	}

	.bar {
		stroke-width: 26;
		stroke-linecap: round;
		stroke: var(--bar-color, #ff3b3b);
		opacity: 0;
		/* Both from the first frame: the colour flow runs under the fade-in instead of being swapped
		   in afterwards. Swapping animations made every bar jump from its fixed colour to wherever the
		   flow had it, all at once, right after the last bar appeared. */
		animation:
			bar-in 0.45s ease-out var(--bar-delay, 0s) forwards,
			flow 6s linear var(--flow-delay, 0s) infinite;
	}

	@keyframes core-in {
		from {
			opacity: 0;
			transform: scale(0.72);
		}
		to {
			opacity: 1;
			transform: scale(1);
		}
	}

	@keyframes play-spin {
		from {
			transform: rotate(0deg);
		}
		to {
			transform: rotate(360deg);
		}
	}

	@keyframes bar-in {
		from {
			opacity: 0;
		}
		to {
			opacity: 1;
		}
	}

	@keyframes flow {
		0%,
		100% {
			stroke: #ff3b3b;
		}
		14.28% {
			stroke: #ff8a1f;
		}
		28.57% {
			stroke: #ffd21f;
		}
		42.85% {
			stroke: #25d366;
		}
		57.14% {
			stroke: #2f7bff;
		}
		71.42% {
			stroke: #5b3bff;
		}
		85.71% {
			stroke: #a63bff;
		}
	}

	@media (prefers-reduced-motion: reduce) {
		.core {
			animation: none;
			opacity: 1;
		}
		.play {
			animation: none;
		}
		.bar {
			opacity: 1;
			animation: flow 6s linear var(--flow-delay, 0s) infinite;
		}
	}
</style>
