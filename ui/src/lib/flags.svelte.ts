// Remote feature flags (Firebase Remote Config, via Rust: src-tauri/src/flags.rs).
//
// Every flag defaults to ON, so a missing Firebase config, a first launch offline or a failed
// invoke leaves the app exactly as it was. Rust holds the truth and pushes a `feature-flags` event
// when Remote Config changes; this store only mirrors it. Rust guards the same flags on its side
// (sign-in and comments commands), so a stale UI cannot keep using a switched-off feature.
import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';

export type FlagName =
	| 'sign_in'
	| 'comments'
	| 'comments_write'
	| 'share'
	| 'lyrics_community'
	| 'community_playlists';

export const flags = $state<Record<FlagName, boolean>>({
	sign_in: true,
	comments: true,
	comments_write: true,
	share: true,
	lyrics_community: true,
	community_playlists: true
});

function apply(next: Partial<Record<string, boolean>>) {
	for (const k of Object.keys(flags) as FlagName[]) {
		if (typeof next[k] === 'boolean') flags[k] = next[k] as boolean;
	}
}

/** Read the current flags once and follow later changes. Returns the unsubscribe. */
export function watchFlags(): () => void {
	invoke<Record<string, boolean>>('feature_flags').then(apply).catch(() => {});
	let un: (() => void) | undefined;
	let gone = false;
	listen<Record<string, boolean>>('feature-flags', (e) => apply(e.payload)).then((u) => {
		if (gone) u();
		else un = u;
	});
	return () => {
		gone = true;
		un?.();
	};
}

/** Posting, voting and editing need the comments panel itself to be on. */
export const commentsWritable = () => flags.comments && flags.comments_write;
