import { Platform } from 'react-native';
import type { UploadJob } from '@amphora/react-native';
import type { Uploads } from './useUploads';

/**
 * What a run on a real device leaves behind for docs/reference/environment-matrix.md. It says what this app saw.
 * A log of the device itself has to say what the system did.
 */
export function reportOf(job: UploadJob, uploads: Uploads): string {
  const { Model, Manufacturer, Brand, systemName } = Platform.constants as Record<string, unknown>;
  return JSON.stringify({
    takenAt: new Date().toISOString(),
    device: { system: systemName ?? 'Android', version: Platform.Version, model: Model, maker: Manufacturer ?? Brand },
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
