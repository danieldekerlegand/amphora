import { NativeEventEmitter } from 'react-native';
import NativeAmphora from './NativeAmphora';
import type { AmphoraEvent, Conditions, ReadyReport, UploadJob, UploadRequest } from './types';

export * from './types';

const emitter = new NativeEventEmitter(NativeAmphora);

let readyPromise: Promise<ReadyReport> | null = null;

/**
 * Await this before showing upload UI.
 *
 * On a cold start after the app was killed mid-upload, this is what turns "we have some rows in
 * a database" into "we know which uploads are still running natively, which are orphaned but
 * resumable, and which are gone". Memoized: safe to call from several components.
 */
export function ready(): Promise<ReadyReport> {
  readyPromise ??= (NativeAmphora.ready() as Promise<ReadyReport>).catch((error) => {
    readyPromise = null; // so that asking again is not answered with the same failure
    throw error;
  });
  return readyPromise;
}

export function enqueue(request: UploadRequest): Promise<string> {
  return NativeAmphora.enqueue(request);
}

export const pause = (id: string) => NativeAmphora.pause(id);
export const resume = (id: string) => NativeAmphora.resume(id);
export const cancel = (id: string) => NativeAmphora.cancel(id);
export const retry = (id: string) => NativeAmphora.retry(id);

/**
 * From now on this upload may use mobile data too. One that waits for Wi-Fi goes on at once. On iOS, if Wi-Fi goes
 * later and the app is suspended, an upload already under way waits until the app is next opened; and one that was
 * under way and had to move to mobile data goes on only while the app is open.
 */
export const allowMobileData = (id: string) => NativeAmphora.allowMobileData(id);

/**
 * Take an upload that is over off the list: completed, failed, expired or canceled. Any other stays. What a
 * completed one left on the server stays too; what the others left is deleted. No event follows.
 */
export const remove = (id: string) => NativeAmphora.remove(id);

export function getJob(id: string): Promise<UploadJob | null> {
  return NativeAmphora.getJob(id).then((job) => (job as UploadJob | null | undefined) ?? null);
}

/** The full registry, the newest first, including completed jobs inside the retention window. */
export function getJobs(): Promise<UploadJob[]> {
  return NativeAmphora.getJobs() as Promise<UploadJob[]>;
}

export function getConditions(): Promise<Conditions> {
  return NativeAmphora.getConditions() as Promise<Conditions>;
}

export function addListener(fn: (event: AmphoraEvent) => void): () => void {
  const sub = emitter.addListener('amphora', fn);
  return () => sub.remove();
}

/**
 * Convenience for the common host-app shape: reconcile, then hand back the surviving jobs.
 *
 * ```ts
 * const { report, jobs } = await restoreUploads();
 * // report.adopted are still transferring; report.recovered were picked back up from the
 * // server's offset; every one of them can be paused or canceled from here.
 * ```
 */
export async function restoreUploads(): Promise<{ report: ReadyReport; jobs: UploadJob[] }> {
  const report = await ready();
  const jobs = await getJobs();
  return { report, jobs };
}
