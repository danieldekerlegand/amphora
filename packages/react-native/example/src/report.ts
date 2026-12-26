import { Platform } from 'react-native';
import type { Device } from './device';
import type { UploadJob } from '@amphora/react-native';
import type { Uploads } from './useUploads';

/**
 * What a run on a real device leaves behind for docs/reference/environment-matrix.md. It says what this app saw.
 * A log of the device itself has to say what the system did.
 */
export function reportOf(job: UploadJob, uploads: Uploads, device: Device | undefined): string {
  return JSON.stringify({
    // This app cannot know these. The cell stays open while one of them is empty.
    forTheTester: { interruption: '', recordingOrLog: '' },
    takenAt: new Date().toISOString(),
    device: device ?? null,
    transport: transport(),
    startedAt: new Date(job.createdAt).toISOString(),
    endedAt: job.completedAt === null ? null : new Date(job.completedAt).toISOString(),
    conditions: uploads.conditions,
    foundAtLaunch: uploads.report,
    // The file and the server are the tester's own business.
    job: { ...job, sourceUri: job.sourceUri.split(':')[0], metadata: undefined },
    heard: uploads.heard
      .filter(({ event }) => 'job' in event && event.job.id === job.id)
      .map(({ at, event }) => ({
        at: new Date(at).toISOString(), type: event.type,
        ...('job' in event && {
          state: event.job.state, blockReason: event.job.blockReason, errorClass: event.job.errorClass,
          bytesTransferred: event.job.bytesTransferred, attemptCount: event.job.attemptCount,
        }),
      })),
  }, null, 2);
}

/** As TransportSelector.select in the Swift port chooses. Android has one. */
function transport(): string {
  if (Platform.OS === 'android') return 'tus transport + bounded worker';
  return parseInt(String(Platform.Version), 10) >= 17 ? 'NativeResumableTransport' : 'TUSKitTransport fallback';
}
