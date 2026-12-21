package com.streambox.streambox.update

/** 系统安装会话走到哪一步 */
internal enum class InstallStage {
    /** 会话已经不在了：装完、失败或作废 */
    GONE,

    /** 还没得到用户同意 */
    PENDING,

    /** 用户已经同意，系统正在装 */
    INSTALLING,
}

/** 应用回到前台，却没等到安装结果时怎么办 */
internal enum class UnansweredStep {
    KEEP_WAITING,

    /** 重新打开系统安装界面 */
    ASK_AGAIN,
    NEEDS_PERMISSION,

    /** 有权限，用户没有确认就离开了安装界面 */
    LEFT,

    /** 会话没了，结果也没送到 */
    LOST,
}

internal object UnansweredInstall {
    /**
     * [progress] 是 SessionInfo.progress，会话不存在时为 null。写完安装包、等用户确认时
     * 是 0.8；用户同意后系统先把它推到 0.9 再开始装（Android 9、11、14 的源码相同）。
     */
    fun stage(progress: Float?): InstallStage = when {
        progress == null -> InstallStage.GONE
        progress > 0.85f -> InstallStage.INSTALLING
        else -> InstallStage.PENDING
    }

    /**
     * [couldInstall] 是上次打开系统安装界面时有没有权限，[canInstall] 是现在有没有。
     *
     * 从没有变成有，说明用户刚在系统弹窗里授权。Android 9 电视版的授权页不返回结果，
     * 系统安装器会直接关掉，也不给回执，要重新打开它。
     */
    fun next(stage: InstallStage, couldInstall: Boolean, canInstall: Boolean): UnansweredStep = when (stage) {
        InstallStage.INSTALLING -> UnansweredStep.KEEP_WAITING
        InstallStage.GONE -> UnansweredStep.LOST
        InstallStage.PENDING -> when {
            !canInstall -> UnansweredStep.NEEDS_PERMISSION
            !couldInstall -> UnansweredStep.ASK_AGAIN
            else -> UnansweredStep.LEFT
        }
    }
}
