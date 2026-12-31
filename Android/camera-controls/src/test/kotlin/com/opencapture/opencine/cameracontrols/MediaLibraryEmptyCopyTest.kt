package com.opencapture.opencine.cameracontrols

import com.opencapture.opencine.vocabulary.MediaLibraryTab
import org.junit.Assert.assertEquals
import org.junit.Test

/** ZIB-413: an empty gallery names the filters before it blames the camera link or the cache. */
class MediaLibraryEmptyCopyTest {
    @Test fun offlineFilteredGalleryNamesTheFiltersNotTheCache() {
        assertEquals(MediaLibraryCopy.FILTER_EMPTY,
            MediaLibraryCopy.emptySubtitle(isLive = false, hasListedClips = true, activeFilterCount = 1, category = MediaLibraryTab.ALL))
        assertEquals(MediaLibraryCopy.FILTER_EMPTY,
            MediaLibraryCopy.emptySubtitle(isLive = true, hasListedClips = true, activeFilterCount = 2, category = MediaLibraryTab.VIDEOS))
    }

    @Test fun offlineWithoutFiltersKeepsTheLinkAndCacheCopy() {
        assertEquals(MediaLibraryCopy.DISCONNECTED,
            MediaLibraryCopy.emptySubtitle(isLive = false, hasListedClips = false, activeFilterCount = 0, category = MediaLibraryTab.ALL))
        assertEquals(MediaLibraryCopy.DISCONNECTED_EMPTY_CACHE,
            MediaLibraryCopy.emptySubtitle(isLive = false, hasListedClips = true, activeFilterCount = 0, category = MediaLibraryTab.PHOTOS))
    }

    /** Hardware pass 5.7: the heading names the state, never "No clips yet" over a filtered or offline card. */
    @Test fun titleNamesTheStateNotAnEmptyCard() {
        val copy = MediaLibraryCopy
        assertEquals(copy.LISTING_TITLE, copy.emptyTitle(listing = true, isLive = true, hasListedClips = false, activeFilterCount = 0))
        assertEquals(copy.FILTER_EMPTY_TITLE, copy.emptyTitle(listing = false, isLive = false, hasListedClips = true, activeFilterCount = 1))
        assertEquals(copy.FILTER_EMPTY_TITLE, copy.emptyTitle(listing = false, isLive = true, hasListedClips = true, activeFilterCount = 2))
        assertEquals(copy.DISCONNECTED_TITLE, copy.emptyTitle(listing = false, isLive = false, hasListedClips = false, activeFilterCount = 0))
        assertEquals(copy.NO_CACHED_TITLE, copy.emptyTitle(listing = false, isLive = false, hasListedClips = true, activeFilterCount = 0))
        assertEquals(copy.EMPTY_TITLE, copy.emptyTitle(listing = false, isLive = true, hasListedClips = false, activeFilterCount = 0))
    }

    /** Hardware pass 5.7: offline, the gallery lists only what this phone cached and says so. */
    @Test fun disconnectedGalleryHintSaysOnlyCachedClipsShow() {
        assertEquals(MediaLibraryCopy.DISCONNECTED_CACHED_ONLY, MediaLibraryCopy.galleryHint(fetching = false, selecting = false, isLive = false))
        assertEquals(MediaLibraryCopy.BROWSE_HINT, MediaLibraryCopy.galleryHint(fetching = false, selecting = false, isLive = true))
        assertEquals(MediaLibraryCopy.SELECTING_HINT, MediaLibraryCopy.galleryHint(fetching = false, selecting = true, isLive = false))
    }

    /** On a network where the camera keeps its files, the page says that only clips on this phone are
     * shown, how many are not, and where those open. Same table as Swift. */
    @Test fun heldFilesNoticeSaysWhatIsShownAndWhereTheRestOpens() {
        assertEquals("Only clips on this phone are shown. 9 more are on the camera and open on its own Wi-Fi.",
            MediaLibraryCopy.filesHeldNotice(hidden = 9))
        assertEquals("Only clips on this phone are shown. 1 more is on the camera and opens on its own Wi-Fi.",
            MediaLibraryCopy.filesHeldNotice(hidden = 1))
        assertEquals("Only clips on this phone are shown. New clips open on the camera’s own Wi-Fi.",
            MediaLibraryCopy.filesHeldNotice(hidden = 0))
    }

    /** Nothing in the tab is on this phone: the page says so instead of claiming an empty card. */
    @Test fun heldFilesEmptyPageNamesTheTabAndWhereItsClipsAre() {
        assertEquals("No clips on this phone", MediaLibraryCopy.filesHeldEmptyTitle(MediaLibraryTab.ALL))
        assertEquals("No photos on this phone", MediaLibraryCopy.filesHeldEmptyTitle(MediaLibraryTab.PHOTOS))
        assertEquals("12 are on the camera and open on its own Wi-Fi.", MediaLibraryCopy.filesHeldEmpty(hidden = 12))
        assertEquals("1 is on the camera and opens on its own Wi-Fi.", MediaLibraryCopy.filesHeldEmpty(hidden = 1))
    }
}
