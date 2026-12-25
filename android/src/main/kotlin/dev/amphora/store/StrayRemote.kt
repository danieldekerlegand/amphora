package dev.amphora.store

import androidx.room.Entity
import androidx.room.PrimaryKey

/** A remote no job points at any more, until its DELETE lands. Nothing else on the device knows its URL. */
@Entity(tableName = "stray_remote")
data class StrayRemote(@PrimaryKey val uploadUrl: String)

/**
 * A completed upload whose job is gone from the registry. It is the host's to keep, and this is all that is left to
 * say so: a server that names an upload after its file can have given another job the same URL, before or since.
 */
@Entity(tableName = "kept_remote")
data class KeptRemote(@PrimaryKey val uploadUrl: String)
