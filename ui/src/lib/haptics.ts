import { haptic } from './api';

/** Anything a finger presses to do something. */
const PRESSABLE =
	'button, a[href], [role="button"], [role="menuitem"], [role="menuitemradio"], [role="menuitemcheckbox"], ' +
	'[role="switch"], [role="tab"], [role="option"], [role="checkbox"], [role="radio"], summary, label[for]';

/**
 * A light tap for every press on the app's controls, and a selection tick when a slider is
 * released (iPhone and iPad only; elsewhere `haptic` sends nothing). Controls that matter more
 * (play, next, shuffle, like) call `haptic` themselves with a firmer kind, and the dedupe in
 * `haptic` lets that one win: this listener runs after the control's own handler.
 */
export function installHaptics(): () => void {
	if (typeof document === 'undefined' || !/iPhone|iPad|iPod/.test(navigator.userAgent)) return () => {};
	const onClick = (e: Event) => {
		const t = e.target;
		if (!(t instanceof Element)) return;
		const el = t.closest(PRESSABLE);
		if (!el || el.hasAttribute('disabled') || el.getAttribute('aria-disabled') === 'true') return;
		// After the control's own handlers, so one of those that buzzes comes first.
		setTimeout(() => haptic('light'), 0);
	};
	const onRelease = (e: Event) => {
		const t = e.target;
		if (t instanceof Element && t.closest('[role="slider"], input[type="range"]')) haptic('selection');
	};
	document.addEventListener('click', onClick);
	document.addEventListener('pointerup', onRelease);
	return () => {
		document.removeEventListener('click', onClick);
		document.removeEventListener('pointerup', onRelease);
	};
}
