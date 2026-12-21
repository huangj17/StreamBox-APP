package com.streambox.streambox.update

import org.junit.Assert.assertEquals
import org.junit.Test

class UnansweredInstallTest {
    private fun next(progress: Float?, couldInstall: Boolean, canInstall: Boolean) =
        UnansweredInstall.next(UnansweredInstall.stage(progress), couldInstall, canInstall)

    @Test fun reopensTheInstallerAfterPermissionWasGrantedInsideIt() {
        assertEquals(UnansweredStep.ASK_AGAIN, next(0.8f, couldInstall = false, canInstall = true))
        // 重新打开过一次后还是没有确认，就当用户离开了，不再反复弹
        assertEquals(UnansweredStep.LEFT, next(0.8f, couldInstall = true, canInstall = true))
    }

    @Test fun keepsWaitingWhileTheSystemIsInstalling() {
        for (could in listOf(false, true)) for (can in listOf(false, true)) {
            assertEquals(UnansweredStep.KEEP_WAITING, next(0.9f, could, can))
        }
    }

    @Test fun asksForPermissionOnlyWhenTheSessionStillWaitsForTheUser() {
        assertEquals(UnansweredStep.NEEDS_PERMISSION, next(0.8f, couldInstall = false, canInstall = false))
        assertEquals(UnansweredStep.LOST, next(null, couldInstall = false, canInstall = false))
    }
}
