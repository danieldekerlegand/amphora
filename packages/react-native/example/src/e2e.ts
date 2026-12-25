import {
  addListener, allowMobileData, cancel, enqueue, getConditions, getJob, getJobs, pause, ready, remove, resume, retry,
  type AmphoraEvent, type UploadJob, type UploadRequest,
} from '@amphora/react-native';

export type E2eProps = { source: string; endpoint: string };

/**
 * Every method and event of the module, from JavaScript through the native side to a server and back.
 * e2e/android.sh and e2e/ios.sh start the app with the properties that lead here, and read the log.
 */
export async function runE2e({ source, endpoint }: E2eProps): Promise<void> {
  const events: AmphoraEvent[] = [];
  const unsubscribe = addListener((event) => events.push(event));
  try {
    const report = await ready();
    check(typeof report.orphanedFilesRemoved === 'number', `ready: ${JSON.stringify(report)}`);

    const request: UploadRequest = {
      sourceUri: source, endpoint, contentType: 'application/octet-stream', metadata: { filename: 'e2e.bin' }, groupId: 'e2e',
    };
    const id = await enqueue(request);
    const done = await until(() => finished(id));
    if (done.state !== 'COMPLETED') throw new Error(`the upload ended ${done.state}: ${done.errorClass} ${done.errorDetail}`);
    check(done.bytesTransferred === done.sizeBytes && done.groupId === 'e2e' && done.metadata.filename === 'e2e.bin', JSON.stringify(done));
    await until(async () => events.find((event) => event.type === 'completed' && event.job.id === id));
    check(events.some((event) => event.type === 'progress' && event.id === id && event.sizeBytes === done.sizeBytes), 'no progress');
    check(events.some((event) => event.type === 'stateChanged' && event.job.id === id), 'no state change');

    const other = await enqueue(request);
    await pause(other);
    await until(async () => (await getJob(other))?.state === 'PAUSED');
    await resume(other);
    await until(async () => (await getJob(other))?.state !== 'PAUSED');
    await cancel(other);
    await until(async () => (await getJob(other))?.state === 'CANCELED');
    await retry(other); // does nothing to a canceled job
    check((await getJob(other))?.state === 'CANCELED', 'a canceled job was retried');

    const ids = (await getJobs()).map((job) => job.id);
    check(ids.includes(id) && ids.includes(other), 'getJobs left one out');
    const nowhere = await getJob('no such job');
    check(nowhere === null, `a job from nowhere: ${JSON.stringify(nowhere)}`);

    await allowMobileData(id); // over, so there is nothing for it to change
    const last = await enqueue(request);
    await remove(last); // not over, so it stays
    check((await getJob(last)) !== null, 'an unfinished job was removed');
    await cancel(last);
    await until(async () => (await getJob(last))?.state === 'CANCELED');
    await remove(last);
    check((await getJob(last)) === null, 'a canceled job was not removed');

    const conditions = await getConditions();
    check(['METERED', 'UNMETERED'].includes(conditions.network) && conditions.freeBytes > done.sizeBytes, JSON.stringify(conditions));

    const refusal = await enqueue({ ...request, networkPolicy: 'WIFI' as never }).then(() => null, (error) => error);
    check(refusal?.code === 'E_REQUEST', `a wrong request was answered with ${refusal?.code}`);

    if (wrong.length > 0) throw new Error(wrong.join('; '));
    console.log(`AMPHORA-E2E PASS ${done.sizeBytes} bytes, ${events.length} events`);
  } catch (error) {
    console.log(`AMPHORA-E2E FAIL ${error}`);
  } finally {
    unsubscribe();
  }

  async function finished(id: string): Promise<UploadJob | null> {
    const job = await getJob(id);
    return job && ['COMPLETED', 'FAILED', 'EXPIRED'].includes(job.state) ? job : null;
  }
}

const wrong: string[] = [];

/** Goes on, so that one run says everything that is wrong. */
function check(holds: boolean, otherwise: string): void {
  if (!holds) wrong.push(otherwise);
}

async function until<T>(look: () => Promise<T | null | undefined | false>): Promise<T> {
  for (let tries = 0; tries < 600; tries += 1) {
    const found = await look();
    if (found) return found;
    await new Promise<void>((resolve) => setTimeout(resolve, 200));
  }
  throw new Error(`gave up waiting for ${look}`);
}
