package dev.amphora.store

import androidx.room.Entity
import androidx.room.PrimaryKey

/** A remote no job points at any more, until its DELETE lands. Nothing else on the device knows its URL. */
@Entity(tableName = "stray_remote")
data class StrayRemote(@PrimaryKey val uploadUrl: String)
