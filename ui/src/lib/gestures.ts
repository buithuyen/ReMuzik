import { haptic } from './api';
// Touch gestures that make the app behave like a native one. Plain DOM, no dependencies; each is an
// attachment (`{@attach …}`) so Svelte tears the listeners down with the element.

/** The nearest ancestor that scrolls vertically. */
function scrollParent(node: HTMLElement): HTMLElement | null {
	let el = node.parentElement;
	while (el) {
		const oy = getComputedStyle(el).overflowY;
		if (oy === 'auto' || oy === 'scroll') return el;
		el = el.parentElement;
	}
	return null;
}

const reducedMotion = () =>
	typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches;

/**
 * Parallax for a cover that sits behind a header: it travels at a fraction of the scroll speed, so
 * the page slides over it, and it stretches when the list is pulled past the top. The layer has to
 * start at (or above) the header's top edge: moving it down only ever uncovers what is already
 * scrolled out of sight.
 */
export function parallax(speed = 0.4) {
	return (node: HTMLElement) => {
		const scroller = scrollParent(node);
		if (!scroller || reducedMotion()) return;
		let raf = 0;
		const apply = () => {
			raf = 0;
			const st = scroller.scrollTop;
			// Scrolled down: the cover trails at a fraction of the speed. Pulled past the top (the
			// rubber band): the content is carried down with the finger, so the cover is pinned to the
			// top edge instead (moved up by the same amount) and stretched to keep covering the
			// header, where it would otherwise leave the bare background showing above it.
			const h = node.offsetHeight || 400;
			const y = st > 0 ? st * speed : st;
			const s = st < 0 ? 1 + -st / h : 1;
			node.style.transformOrigin = '50% 0';
			node.style.transform = `translate3d(0, ${y.toFixed(1)}px, 0) scale(${s.toFixed(3)})`;
		};
		const on = () => {
			if (!raf) raf = requestAnimationFrame(apply);
		};
		node.style.willChange = 'transform';
		scroller.addEventListener('scroll', on, { passive: true });
		apply();
		return () => {
			scroller.removeEventListener('scroll', on);
			if (raf) cancelAnimationFrame(raf);
			node.style.transform = '';
			node.style.willChange = '';
		};
	};
}

/**
 * Swipe a row sideways to act on it, the way a native list does: the row follows the finger, a
 * coloured action shows behind it, and past the threshold letting go commits (the row slides off
 * and `onCommit` runs); short of it the row springs back. Vertical movement hands the touch back
 * to scrolling.
 */
export function swipeAction(opts: {
	onCommit: () => void;
	/** Which way commits. */
	direction?: 'left' | 'right';
	threshold?: number;
	/** Colour revealed behind the row. */
	background?: string;
	label?: string;
}) {
	const { onCommit, direction = 'left', threshold = 96, background = '#b91c1c', label = '' } = opts;
	return (node: HTMLElement) => {
		const sign = direction === 'left' ? -1 : 1;
		const under = document.createElement('div');
		under.setAttribute('aria-hidden', 'true');
		under.style.cssText = `position:absolute;inset:0;z-index:0;display:flex;align-items:center;justify-content:${
			direction === 'left' ? 'flex-end' : 'flex-start'
		};padding:0 24px;background:${background};color:#fff;font:600 14px system-ui,sans-serif;opacity:0;pointer-events:none`;
		under.textContent = label;
		node.style.position = node.style.position || 'relative';
		node.insertBefore(under, node.firstChild);
		let x0 = 0;
		let y0 = 0;
		let tracking = false;
		let swiping = false;
		let dx = 0;
		const content = () => Array.from(node.children).filter((c) => c !== under) as HTMLElement[];
		const move = (px: number, animate: boolean) => {
			for (const c of content()) {
				c.style.transition = animate ? 'transform 220ms cubic-bezier(0.2,0.8,0.2,1)' : 'none';
				c.style.transform = px ? `translate3d(${px}px,0,0)` : '';
				c.style.position = c.style.position || 'relative';
				c.style.zIndex = '1';
				c.style.background = px ? 'var(--card)' : '';
			}
			under.style.opacity = String(Math.min(1, Math.abs(px) / threshold));
		};
		const start = (e: TouchEvent) => {
			if (e.touches.length !== 1) return;
			tracking = true;
			swiping = false;
			x0 = e.touches[0].clientX;
			y0 = e.touches[0].clientY;
			dx = 0;
		};
		const moveEv = (e: TouchEvent) => {
			if (!tracking) return;
			const mx = e.touches[0].clientX - x0;
			const my = e.touches[0].clientY - y0;
			if (!swiping) {
				if (Math.abs(my) > 10 && Math.abs(my) > Math.abs(mx)) return void (tracking = false);
				if (Math.abs(mx) > 12 && Math.abs(mx) > Math.abs(my) * 1.4 && Math.sign(mx) === sign) swiping = true;
				else return;
			}
			const before = Math.abs(dx);
			dx = mx * sign > 0 ? mx : 0;
			// One tick as the row passes the point where letting go commits.
			if (before < threshold && Math.abs(dx) >= threshold) haptic('medium');
			move(dx, false);
		};
		const end = () => {
			if (!tracking) return;
			tracking = false;
			if (swiping && Math.abs(dx) >= threshold) {
				move(sign * node.clientWidth, true);
				setTimeout(onCommit, 180);
			} else {
				move(0, true);
			}
			swiping = false;
		};
		node.addEventListener('touchstart', start, { passive: true });
		node.addEventListener('touchmove', moveEv, { passive: true });
		node.addEventListener('touchend', end);
		node.addEventListener('touchcancel', end);
		return () => {
			node.removeEventListener('touchstart', start);
			node.removeEventListener('touchmove', moveEv);
			node.removeEventListener('touchend', end);
			node.removeEventListener('touchcancel', end);
			under.remove();
			move(0, false);
		};
	};
}

/**
 * Pull down at the top of a scroller to refresh, with the system's feel: resistance as you pull, a
 * spinner that fills, a release past the threshold runs `onRefresh`. Only starts when the scroller
 * is already at the top, so a normal scroll up is untouched.
 */
export function pullToRefresh(
	onRefresh: () => void | Promise<void>,
	enabled: () => boolean = () => true,
	threshold = 76
) {
	return (scroller: HTMLElement) => {
		const ind = document.createElement('div');
		ind.setAttribute('aria-hidden', 'true');
		ind.style.cssText =
			'position:fixed;left:50%;z-index:25;width:36px;height:36px;margin-left:-18px;border-radius:999px;background:var(--card);color:var(--primary);box-shadow:0 2px 10px rgba(0,0,0,.35);display:flex;align-items:center;justify-content:center;opacity:0;pointer-events:none;top:calc(env(safe-area-inset-top) + 4px)';
		ind.innerHTML =
			'<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"><path d="M21 12a9 9 0 1 1-3-6.7"/><path d="M21 4v5h-5"/></svg>';
		document.body.appendChild(ind);
		let y0 = 0;
		let x0 = 0;
		let pulling = false;
		let pull = 0;
		let busy = false;
		const show = (p: number, animate: boolean) => {
			ind.style.transition = animate ? 'transform 220ms ease, opacity 200ms ease' : 'none';
			ind.style.opacity = String(Math.min(1, p / (threshold * 0.8)));
			ind.style.transform = `translateY(${Math.min(p, threshold * 1.4)}px) rotate(${p * 4}deg)`;
		};
		const start = (e: TouchEvent) => {
			if (busy || !enabled() || scroller.scrollTop > 0 || e.touches.length !== 1) return;
			pulling = false;
			y0 = e.touches[0].clientY;
			x0 = e.touches[0].clientX;
			pull = -1;
		};
		const move = (e: TouchEvent) => {
			if (pull < 0 && !pulling && pull !== -1) return;
			if (busy || scroller.scrollTop > 0) return;
			const dy = e.touches[0].clientY - y0;
			const dx = Math.abs(e.touches[0].clientX - x0);
			if (!pulling) {
				if (pull !== -1) return;
				if (dy > 12 && dy > dx * 1.4) pulling = true;
				else return;
			}
			pull = dy * 0.5; // resistance
			show(pull, false);
		};
		const end = async () => {
			if (!pulling) return void (pull = 0);
			pulling = false;
			if (pull >= threshold && !busy) {
				haptic('light');
				busy = true;
				ind.style.transition = 'transform 200ms ease';
				ind.style.transform = `translateY(${threshold * 0.7}px)`;
				ind.animate([{ rotate: '0deg' }, { rotate: '360deg' }], { duration: 700, iterations: Infinity });
				try {
					await onRefresh();
				} finally {
					await new Promise((r) => setTimeout(r, 400));
					busy = false;
					ind.getAnimations().forEach((a) => a.cancel());
					show(0, true);
				}
			} else {
				show(0, true);
			}
			pull = 0;
		};
		scroller.addEventListener('touchstart', start, { passive: true });
		scroller.addEventListener('touchmove', move, { passive: true });
		scroller.addEventListener('touchend', end);
		scroller.addEventListener('touchcancel', end);
		return () => {
			scroller.removeEventListener('touchstart', start);
			scroller.removeEventListener('touchmove', move);
			scroller.removeEventListener('touchend', end);
			scroller.removeEventListener('touchcancel', end);
			ind.remove();
		};
	};
}
