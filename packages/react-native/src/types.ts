/**
 * Shared types for the Amphora RN binding.
 *
 * These mirror the Kotlin and Swift models by hand. `npm run check:types` fails when a name is in one of
 * them and not here. See docs/reference/state-machine.md §1.
 */

export type UploadState =
  | 'PENDING'
  | 'PREPARING'
  | 'CREATING'
  | 'UPLOADING'
  | 'PAUSED'      // user intent — sticky, never auto-resumes
  | 'BLOCKED'     // environmental gate — auto-resumes, never show as an error
  | 'RETRY_WAIT'  // backoff deadline
  | 'FINALIZING'
  | 'RECOVERING'  // launch reconciler is joining this row against the platform task registry
  | 'COMPLETED'
  | 'FAILED'
  | 'CANCELED'
  | 'EXPIRED';    // remote gone, or it lost bytes; restartable from zero if the source survives

export type BlockReason =
  | 'NETWORK_UNAVAILABLE'
  | 'NETWORK_DISALLOWED'
  | 'STORAGE_LOW'
  | 'POWER_LOW'
  | 'FGS_QUOTA_EXHAUSTED'  // Android 15 dataSync 6h/24h budget
  | 'CONCURRENCY_LIMIT'
  | 'REMAINDER_STAGING_DENIED';  // iOS 15 and 16: no room for the copy a background resume needs

export type ErrorClass =
  | 'TRANSIENT' | 'AUTH' | 'PROTOCOL' | 'FATAL'
  | 'LOCAL' | 'SOURCE_GONE' | 'PROTOCOL_VERSION';

/** `STAGED_COPY` once a source that cannot be read from the middle has been copied, which takes its size in disk. */
export type SourceKind =
  | 'FILE' | 'STAGED_COPY'
  | 'CONTENT_URI'                        // Android
  | 'PHOTOS_ASSET' | 'SECURITY_SCOPED';  // iOS

export interface UploadJob {
  id: string;
  groupId: string | null;
  sourceUri: string;
  sourceKind: SourceKind;
  sizeBytes: number;
  contentType: string;
  endpoint: string;
  /** As given at `enqueue`: the place to keep a name to show for it. */
  metadata: Record<string, string>;
  state: UploadState;
  blockReason: BlockReason | null;
  errorClass: ErrorClass | null;
  errorDetail: string | null;
  /** Display hint. The server's offset is the authority; this trails it. */
  bytesTransferred: number;
  /** What the server last said it has. */
  serverOffset: number;
  attemptCount: number;
  nextAttemptAt: number | null;
  createdAt: number;
  updatedAt: number;
  completedAt: number | null;
}

export interface UploadRequest {
  sourceUri: string;
  endpoint: string;
  contentType: string;
  /**
   * For the server. A key has no space or comma in it. `filetype` is sent as `contentType` unless you give another. From
   * iOS 17 only `filename` and `filetype` are sent, because the protocol the system speaks has no place for the rest.
   */
  metadata?: Record<string, string>;
  groupId?: string;
  /** On iOS neither overrides Low Data Mode, which always holds an upload back. */
  networkPolicy?: 'ANY' | 'UNMETERED_ONLY';
  /** Android only. */
  requiresCharging?: boolean;
  maxAttempts?: number;
  /** Supply when the host app can do better than (uri, size, mtime) — e.g. an editable source. */
  fingerprint?: string;
}

/** What decides whether a job may move. A snapshot, to show and not to act on: the native side does that. */
export interface Conditions {
  /** `LOW_DATA` is iOS only, and holds every upload back. */
  network: 'UNAVAILABLE' | 'LOW_DATA' | 'METERED' | 'UNMETERED';
  /** What the system would make room for, not only what is empty now. */
  freeBytes: number;
}

/** Result of the launch reconciliation, surfaced so a host app can report or log it. */
export interface ReadyReport {
  adopted: number;   // still running natively; re-attached without restarting
  recovered: number; // orphaned but resumable from the server's offset
  expired: number;
  failed: number;
  orphanedFilesRemoved: number;
}

export type AmphoraEvent =
  | { type: 'stateChanged'; job: UploadJob }
  | { type: 'progress'; id: string; bytesTransferred: number; sizeBytes: number }
  | { type: 'completed'; job: UploadJob }
  | { type: 'failed'; job: UploadJob };
