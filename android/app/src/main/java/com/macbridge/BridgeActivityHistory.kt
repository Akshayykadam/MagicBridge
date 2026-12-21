package com.macbridge

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.time.Instant

internal object BridgeActivityHistory {
    data class Entry(val title: String, val detail: String, val time: Instant = Instant.now())

    private val items = MutableStateFlow<List<Entry>>(emptyList())
    val entries = items.asStateFlow()

    fun add(title: String, detail: String) {
        items.update { (listOf(Entry(title, detail)) + it).take(20) }
    }

    fun clear() {
        items.value = emptyList()
    }
}
