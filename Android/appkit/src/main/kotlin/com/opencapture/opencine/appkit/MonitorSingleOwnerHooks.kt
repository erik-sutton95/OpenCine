package com.opencapture.opencine.appkit

/**
 * The synchronous `on…` hooks a monitor model offers its composing app have one owner each: the
 * app assigns a hook once, when it builds the model. A second assignment throws instead of
 * silently replacing the first subscriber; a second observer goes through the owner's closure.
 * Swift mirror: `MonitorSingleOwnerHooks` in `OpenCineAppKit`.
 */
internal class MonitorSingleOwnerHooks {
    private val claimed = mutableSetOf<String>()

    fun claim(hook: String) {
        check(claimed.add(hook)) { "$hook already has its owner. Assign it once; call further observers from that closure." }
    }
}
