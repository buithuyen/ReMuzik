<script lang="ts">
    import { flags } from "$lib/flags.svelte";
    import { parallax } from '$lib/gestures';
    import { page } from "$app/state";
    import { goto } from "$app/navigation";
    import { HugeiconsIcon } from "@hugeicons/svelte";
    import {
        PlayIcon,
        MoreVerticalIcon,
        ShuffleIcon,
        PlayListAddIcon,
        Radio02Icon,
        ArrowUpNarrowWideIcon,
        ArrowDownWideNarrowIcon,
        DashboardSquare02Icon,
        Share08Icon,
        BookmarkAdd02Icon,
        BookmarkCheck02Icon,
    } from "@hugeicons/core-free-icons";
    import TrackRow from "$lib/components/TrackRow.svelte";
    import TrackColumns, { chosen } from "$lib/components/TrackColumns.svelte";
    import { availableColumns, fitColumns } from "$lib/trackcolumns";
    import TrackSelectionBar from "$lib/components/TrackSelectionBar.svelte";
    import TrackSelectButton from "$lib/components/TrackSelectButton.svelte";
    import { trackSelection } from "$lib/selection.svelte";
    import TrackFilter, {
        filterTracks,
    } from "$lib/components/TrackFilter.svelte";
    import ReMuzikLoader from "$lib/components/ReMuzikLoader.svelte";
    import Shelf from "$lib/components/Shelf.svelte";
    import ErrorState from "$lib/components/ErrorState.svelte";
    import ArtistLine from "$lib/components/ArtistLine.svelte";
    import ExplicitIcon from "$lib/components/ExplicitIcon.svelte";
    import * as api from "$lib/api";
    import type { AlbumPage, BrowseItem } from "$lib/api";
    import {
        addPick,
        openShare,
        auth,
        enqueue,
        isSaved,
        playback,
        openAddManyToPlaylist,
        playFrom,
        startRadio,
        toast,
        noteLibrary,
        toggleSaved,
    } from "$lib/player.svelte";
    import { getCached, putCached } from "$lib/pagecache";
    import { thumb } from "$lib/thumb";
    import { anchorMenu, fitMenu, NO_ANCHOR, toBody, toPageBar } from "$lib/menu";
    import { t } from "$lib/i18n.svelte";

    let album = $state<AlbumPage | null>(null);
    let loading = $state(true);
    let error = $state<string | null>(null);
    let expanded = $state(false);
    // ⋯ options menu, `fixed` and anchored under the button so the header can't clip it.
    let menuOpen = $state(false);
    let anchor = $state(NO_ANCHOR);

    function openMenu(e: MouseEvent) {
        anchor = anchorMenu(e);
        menuOpen = true;
    }
    // Header filter box: matches title / artist / album.
    let query = $state("");

    const id = $derived(page.params.id ?? "");
    // The rows actually on screen. Identical to `album.items` with no query typed.
    const shown = $derived(filterTracks(album?.items ?? [], query));
    const selection = trackSelection(() => album?.items ?? [], () => shown, () => `${auth.epoch}:${id}`);
    // The optional columns (`TrackColumns`). Album is never one here: every row would repeat the title.
    const availCols = $derived(availableColumns(album?.items ?? [], true));
    let listPx = $state(0);
    const cols = $derived(fitColumns(availCols.filter((c) => chosen.list.includes(c)), listPx));
    // A local album has no YouTube playlist behind it: nothing to save or add to a playlist.
    // Playing, shuffling and Shortcuts all work exactly the same.
    const isLocal = $derived(api.isLocalId(id));
    const nowId = $derived(playback.now?.videoId);

    async function load(aid: string) {
        const key = `album:${aid}`;
        const hit = getCached<AlbumPage>(key);
        if (hit) {
            album = hit;
            loading = false;
        } else {
            loading = true;
            album = null;
        }
        error = null;
        expanded = false;
        query = "";
        try {
            const fresh = await api.getAlbum(aid);
            if (aid !== id) return; // superseded by navigation — drop the stale response
            album = fresh;
            putCached(key, fresh);
        } catch (e) {
            if (aid !== id) return;
            if (!hit) error = String(e);
        } finally {
            if (aid === id) loading = false;
        }
    }

    $effect(() => {
        if (id) load(id);
    });

    // A local track deleted off disk vanishes from the open page too, header count included: the
    // page is rebuilt from SQLite (already pruned) rather than patched, so nothing can go stale.
    // An album whose last file is gone has no page left to show — step back to the library.
    $effect(() => {
        const un = api.onLocalChanged(async (removed) => {
            const a = album;
            if (!isLocal || !a) return;
            const gone = new Set(removed);
            const items = a.items.filter((i) => !gone.has(i.video_id));
            if (items.length === a.items.length) return; // not this album
            a.items = items; // the row goes now; the refetch below repairs the header counts
            await load(id);
            if (!album?.items.length) goto("/library?tab=local");
        });
        return () => un.then((f) => f());
    });

    // This album as a card, for the sidebar's last-played sort and the Shortcuts grid.
    const asItem = (): BrowseItem => ({
        // A local artist opens this route too — it stays an artist on the Shortcuts grid, so the
        // tile keeps its circle (see browse.ts `hrefFor`).
        kind: id.startsWith(api.LOCAL_ARTIST_PREFIX) ? "artist" : "album",
        id,
        title: album?.title ?? "Album",
        subtitle: album?.artist,
        thumbnail: album?.thumbnail,
        // Recently played keeps this object as the card it draws, so without the flag an album
        // played from its own page would lose the mark it has everywhere else.
        explicit: album?.explicit,
    });

    // `start` indexes the rows on screen, which a filter narrows. The queue is always the whole
    // album: the search box finds a track, it doesn't decide what plays after it, so playing a
    // match has to leave the same queue behind as scrolling to that row would.
    function playAll(start: number | null) {
        if (!album) return;
        const at = start === null ? null : album.items.indexOf(shown[start]);
        playFrom(asItem(), album.items, at === -1 ? null : at, album.playlistId);
    }
    function radio() {
        if (!album?.playlistId) return;
        menuOpen = false;
        startRadio("playlist", album.playlistId, album.title);
    }
    function shuffle() {
        if (!album?.items.length) return;
        menuOpen = false;
        // Real order + shuffle flag — the backend shuffles (fresh each time, restorable).
        playFrom(asItem(), album.items, null, album.playlistId, true);
    }
    // Saved on YouTube (signed in) or on this machine (signed out, and anything saved before the
    // user ever signed in). The button reads both, so a local save can't show as "Save to library"
    // while its tile sits in the library.
    const savedHere = $derived(isSaved(id));
    const inLibrary = $derived((album?.inLibrary ?? false) || savedHere);

    // Signed in, saving an album is a "like" on its audio playlist: optimistic, the button flips now
    // and reverts if YouTube rejects it (mutating `album` updates the page cache, which holds this
    // same object). Signed out there is nobody to tell, so it goes in the local library instead.
    let savingLibrary = $state(false);
    async function toggleLibrary() {
        const a = album;
        if (!a || savingLibrary) return;
        const next = !inLibrary;
        if (!auth.account?.signedIn || !a.playlistId) {
            toggleSaved(asItem());
            toast.success(next ? t('library.saved_to_library') : t('toasts.removed_from_library'));
            return;
        }
        // Signed in: YouTube owns it from here. The local row is kept in step rather than dropped,
        // so a card's ⋯ menu elsewhere shows the album as being in the library (and it still renders
        // offline); `noteLibrary` flags it synced, so nothing offers a local-only removal.
        if (a.inLibrary === next) {
            noteLibrary(asItem(), next);
            toast.success(next ? t('library.saved_to_library') : t('toasts.removed_from_library'));
            return; // YouTube already agrees; only the local row had to move
        }
        a.inLibrary = next;
        savingLibrary = true;
        try {
            await api.setAlbumSaved(a.playlistId, next);
            noteLibrary(asItem(), next);
            toast.success(next ? t('library.saved_to_library') : t('toasts.removed_from_library'));
        } catch (e) {
            a.inLibrary = !next;
            toast.error(String(e));
        } finally {
            savingLibrary = false;
        }
    }

    function queue(next: boolean) {
        if (!album?.items.length) return;
        menuOpen = false;
        enqueue(album.items, next, album.title, album.continuation);
    }

    function saveToPlaylist() {
        if (!album?.items.length) return;
        menuOpen = false;
        openAddManyToPlaylist(album.items);
    }

    // A shelf's "See all" opens the same grid route the artist page uses.
    function showMore(s: { title: string; moreBrowseId?: string; moreParams?: string }) {
        const q = new URLSearchParams({ id: s.moreBrowseId!, title: s.title });
        if (s.moreParams) q.set("params", s.moreParams);
        goto(`/list?${q.toString()}`);
    }
</script>

{#if loading}
    <div class="flex h-full items-center justify-center"><ReMuzikLoader /></div>
{:else if error}
    <div class="p-6"><ErrorState message={error} onRetry={() => load(id)} /></div>
{:else if album}
  <!-- Wide (landscape): the album on the left, held in place, its tracks scroll on the right. -->
  <div class="wide:grid wide:grid-cols-[minmax(15rem,20rem)_minmax(0,1fr)] wide:items-start">
    <!-- Header with the blurred album cover as a hero backdrop -->
    <div class="content-in relative wide:sticky wide:top-0" style="margin-top: calc(-1 * env(safe-area-inset-top)); padding-top: env(safe-area-inset-top)">
        <!-- The wash and its fade share one layer (`art-wash` on the wrapper): see HomeHero. -->
        <div data-wide-static class="art-wash absolute inset-0 overflow-hidden wide:[mask-image:linear-gradient(to_right,black_45%,transparent_92%)]" {@attach parallax()}>
            {#if album.thumbnail}
                <!-- Blurred backdrop: blur-2xl destroys any detail a bigger source would carry, so
                     ask for the smallest thing that still reads as the cover's colours. -->
                <img
                    src={thumb(album.thumbnail, 96)}
                    alt=""
                    class="absolute inset-0 h-full w-full scale-110 object-cover opacity-50 blur-2xl"
                />
            {/if}
            <div
                class="absolute inset-0 bg-gradient-to-t from-background via-background/75 to-background/40"
            ></div>
        </div>

        <!-- Search, select and ⋯ ride the navigation bar beside the back button (see `toPageBar`). -->
        <div class="contents" {@attach toPageBar}>
            <TrackFilter
                class="max-w-72 min-w-0 flex-1"
                bind:value={query}
                placeholder={t("common.search_this_album")}
            />
            <TrackSelectButton
                {selection}
                class="flex size-10 shrink-0 cursor-pointer items-center justify-center rounded-full bg-background/60 shadow-md ring-1 ring-foreground/10 backdrop-blur-md active:scale-95"
            />
            <button
                type="button"
                class="flex size-10 shrink-0 cursor-pointer items-center justify-center rounded-full bg-background/60 text-foreground shadow-md ring-1 ring-foreground/10 backdrop-blur-md active:scale-95"
                onclick={openMenu}
                aria-label={t("a11y.more_options")}
            >
                <HugeiconsIcon icon={MoreVerticalIcon} class="h-5 w-5" />
            </button>
        </div>

        <div class="relative flex flex-col items-center gap-4 p-4 pt-16 text-center tablet:mx-auto tablet:max-w-3xl tablet:items-start tablet:px-6 tablet:text-left wide:max-h-[calc(100dvh-7.5rem)] wide:justify-start wide:gap-2 wide:overflow-y-auto wide:pt-16">
            <div class="flex w-full flex-col items-center gap-4 tablet:flex-row tablet:items-end tablet:gap-6">
                {#if album.thumbnail}
                    <img
                        src={thumb(album.thumbnail, 400)}
                        alt=""
                        style="max-width:none"
                        class="size-44 shrink-0 rounded-xl object-cover shadow-2xl tablet:size-56 wide:size-[min(8.5rem,22dvh)]"
                    />
                {:else}
                    <div
                        class="size-44 shrink-0 rounded-xl bg-muted tablet:size-56 wide:size-[min(8.5rem,22dvh)]"
                    ></div>
                {/if}
                <div class="min-w-0 w-full">
                    <div
                        class="text-xs font-semibold uppercase tracking-wide text-muted-foreground wide:hidden"
                    >
                        {album.subtitle ?? "Album"}
                    </div>
                    <h1
                        class="mt-1 font-heading text-2xl font-bold tracking-tight drop-shadow tablet:text-4xl"
                    >
                        {album.title ?? "Album"}
                    </h1>
                    <div
                        class="mt-2 flex flex-wrap items-center justify-center gap-x-2 gap-y-1 text-sm text-muted-foreground tablet:justify-start"
                    >
                        {#if album.explicit}
                            <ExplicitIcon class="h-4 w-4 shrink-0" />
                        {/if}
                        {#if album.artist}
                            <span
                                class="flex items-center gap-1.5 font-medium text-foreground"
                            >
                                {#if album.artistThumbnail}
                                    <img
                                        src={album.artistThumbnail}
                                        alt=""
                                        class="h-5 w-5 rounded-full object-cover"
                                    />
                                {/if}
                                <ArtistLine
                                    runs={album.artistRuns}
                                    text={album.artist}
                                />
                            </span>
                        {/if}
                        {#if album.secondSubtitle}
                            <span class="text-muted-foreground/60">•</span>
                            <span>{album.secondSubtitle}</span>
                        {/if}
                    </div>
                </div>
            </div>

            {#if album.description}
                <div class="max-w-2xl wide:order-3">
                    <p
                        class="text-sm text-foreground/80 {expanded
                            ? ''
                            : 'line-clamp-2'}"
                    >
                        {album.description}
                    </p>
                    <button
                        class="mt-1 cursor-pointer text-xs font-semibold uppercase text-muted-foreground hover:text-foreground"
                        onclick={() => (expanded = !expanded)}
                    >
                        {expanded ? t("common.less") : t("common.more")}
                    </button>
                </div>
            {/if}

            <!-- Controls -->
            <div class="relative flex w-full items-center justify-center gap-3 tablet:justify-start tablet:[&>button]:flex-none tablet:[&>button]:px-8 wide:order-2 wide:[&>button]:min-w-0 wide:[&>button]:px-3">
                <button
                    class="flex min-h-11 flex-1 cursor-pointer items-center justify-center gap-2 rounded-full bg-primary px-4 py-2.5 text-sm font-semibold text-foreground transition active:opacity-90 disabled:opacity-50"
                    onclick={() => playAll(null)}
                    disabled={!album.items.length}
                >
                    <HugeiconsIcon icon={PlayIcon} class="h-4 w-4" /> {t("player.play")}
                </button>
                <button
                    class="flex min-h-11 flex-1 cursor-pointer items-center justify-center gap-2 rounded-full border px-4 py-2.5 text-sm font-semibold transition hover:bg-accent/10 disabled:opacity-50"
                    onclick={shuffle}
                    disabled={!album.items.length}
                >
                    <HugeiconsIcon icon={ShuffleIcon} class="h-4 w-4" /> {t("common.shuffle")}
                </button>
                <!-- Local albums are already in the Local tab; everything else is savable, signed
                     in or not. -->
                {#if !isLocal}
                    <button
                        class="flex size-11 shrink-0 cursor-pointer items-center justify-center gap-2 rounded-full border text-sm font-semibold transition hover:bg-accent/10 disabled:opacity-50 sm:size-auto sm:min-h-11 sm:flex-1 sm:px-4"
                        title={inLibrary ? t("library.in_library") : t("library.save_to_library")}
                        aria-label={inLibrary ? t("library.in_library") : t("library.save_to_library")}
                        class:border-primary={inLibrary}
                        class:text-primary={inLibrary}
                        onclick={toggleLibrary}
                        disabled={savingLibrary}
                    >
                        <!-- altIcon/showAlt, not a ternary: `icon` is read once at mount. -->
                        <HugeiconsIcon
                            icon={BookmarkAdd02Icon}
                            altIcon={BookmarkCheck02Icon}
                            showAlt={inLibrary}
                            class="h-4 w-4"
                        />
                        <span class="hidden whitespace-nowrap sm:inline wide:hidden">
                            {inLibrary ? t("library.in_library") : t("library.save_to_library")}
                        </span>
                    </button>
                {/if}
                {#if menuOpen}
                    <!-- Moved to <body>: the header clips its overflow, and a menu opened from the
                         bottom of it would be cut off. -->
                    <button
                        class="fixed inset-0 z-40 cursor-default"
                        onclick={() => (menuOpen = false)}
                        oncontextmenu={(e) => {
                            e.preventDefault();
                            menuOpen = false;
                        }}
                        aria-label={t("a11y.close_menu")}
                        {@attach toBody}
                    ></button>
                    <div
                        class="fixed z-50 min-w-48 animate-in rounded-lg border bg-popover p-1 text-popover-foreground shadow-xl duration-150 fade-in-0 zoom-in-95"
                        style={anchor.style}
                        {@attach toBody}
                        {@attach fitMenu(anchor)}
                    >
                        <button
                            class="flex w-full cursor-pointer items-center gap-2 rounded-md px-2 py-1.5 text-left text-sm hover:bg-accent/10"
                            onclick={() => queue(true)}
                        >
                            <HugeiconsIcon
                                icon={ArrowUpNarrowWideIcon}
                                class="h-4 w-4"
                            /> {t("player.play_next")}
                        </button>
                        <button
                            class="flex w-full cursor-pointer items-center gap-2 rounded-md px-2 py-1.5 text-left text-sm hover:bg-accent/10"
                            onclick={() => queue(false)}
                        >
                            <HugeiconsIcon
                                icon={ArrowDownWideNarrowIcon}
                                class="h-4 w-4"
                            /> {t("player.add_to_queue")}
                        </button>
                        <!-- The album's audio playlist is what a radio seeds from; an album page
                             without one (rare) has nothing to ask YouTube for. -->
                        {#if !isLocal && album.playlistId}
                            <button
                                class="flex w-full cursor-pointer items-center gap-2 rounded-md px-2 py-1.5 text-left text-sm hover:bg-accent/10"
                                onclick={radio}
                            >
                                <HugeiconsIcon
                                    icon={Radio02Icon}
                                    class="h-4 w-4"
                                /> {t("player.start_radio")}
                            </button>
                        {/if}
                        <!-- A local album too: files can go in a playlist on this machine. -->
                        <button
                            class="flex w-full cursor-pointer items-center gap-2 rounded-md px-2 py-1.5 text-left text-sm hover:bg-accent/10"
                            onclick={saveToPlaylist}
                        >
                            <HugeiconsIcon
                                icon={PlayListAddIcon}
                                class="h-4 w-4"
                            /> {t("player.save_to_playlist")}
                        </button>
                        <button
                            class="flex w-full cursor-pointer items-center gap-2 rounded-md px-2 py-1.5 text-left text-sm hover:bg-accent/10"
                            onclick={() => {
                                menuOpen = false;
                                addPick(asItem());
                            }}
                        >
                            <HugeiconsIcon
                                icon={DashboardSquare02Icon}
                                class="h-4 w-4"
                            /> {t("home.add_shortcut")}
                        </button>
                        {#if !isLocal && flags.share}
                            <button
                                class="flex w-full cursor-pointer items-center gap-2 rounded-md px-2 py-1.5 text-left text-sm hover:bg-accent/10"
                                onclick={() => {
                                    menuOpen = false;
                                    openShare(asItem());
                                }}
                            >
                                <HugeiconsIcon
                                    icon={Share08Icon}
                                    class="h-4 w-4"
                                /> {t("player.share")}
                            </button>
                        {/if}
                    </div>
                {/if}
            </div>
        </div>
    </div>

    <div class="min-w-0">
    <!-- Wide: room for the page bar (search, select, ⋯) above the first row. -->
    <div class="hidden h-14 wide:block"></div>
    <!-- Numbered track list -->
    <div class="content-in p-4 pt-2 wide:pt-0">
        <TrackSelectionBar {selection} from={album.title} />
        {#if shown.length}
            <!-- Its width decides which columns fit (`fitColumns`). -->
            <div bind:clientWidth={listPx}>
                <TrackColumns available={availCols} columns={cols} selecting={selection.active} />
                {#each shown as item, i (JSON.stringify([item.video_id, i]))}
                    <TrackRow
                        song={item}
                        {selection}
                        selectionKey={selection.visibleKeys[i]}
                        index={i}
                        hideThumb
                        columns={cols}
                        active={item.video_id === nowId}
                        onplay={() => playAll(i)}
                        onAdd={() => openAddManyToPlaylist([item])}
                    />
                {/each}
            </div>
        {:else}
            <p class="p-4 text-sm text-muted-foreground">
                {query.trim()
                    ? t("library.no_matching_tracks", { query: query.trim() })
                    : t("library.empty_album")}
            </p>
        {/if}
    </div>

    <!-- Other versions of this release, and what sits near it. Ruled off from the tracks so the
         page reads as the album first and its surroundings second. -->
    {#if album.sections?.length}
        <div class="content-in mt-2 flex flex-col gap-6 border-t px-4 pb-6 pt-6">
            {#each album.sections as section, i (i + ":" + section.title)}
                <Shelf
                    title={section.title}
                    items={section.items}
                    onMore={section.moreBrowseId
                        ? () => showMore(section)
                        : undefined}
                />
            {/each}
        </div>
    {/if}
    </div>
  </div>
{/if}
