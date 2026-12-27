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
    const id = await enqueue({
      ...request, networkPolicy: 'ANY', requiresCharging: false, maxAttempts: 5, fingerprint: 'e2e-1',
    });
    const done = await until(() => finished(id));
    if (done.state !== 'COMPLETED') throw new Error(`the upload ended ${done.state}: ${done.errorClass} ${done.errorDetail}`);
    check(done.bytesTransferred === done.sizeBytes && done.groupId === 'e2e' && done.metadata.filename === 'e2e.bin', JSON.stringify(done));
    checkJob(done, { serverOffset: done.sizeBytes, contentType: request.contentType, sourceUri: source, endpoint });
    check(typeof done.completedAt === 'number' && done.completedAt >= done.createdAt, 'completed at no time');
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

    // The way to the same server by e2e/lib.sh's slow road, to be paused half way.
    const slow = await enqueue({ ...request, endpoint: endpoint.replace(':18091', ':18093') });
    const sent = () => events.reduce((most, event) => (event.type === 'progress' && event.id === slow ? Math.max(most, event.bytesTransferred) : most), 0);
    await until(async () => sent() > 0);
    await pause(slow);
    const paused = await until(async () => { const job = await getJob(slow); return job?.state === 'PAUSED' && job; });
    check(sent() < done.sizeBytes, 'the slow upload was over before it was paused');
    check(paused.bytesTransferred >= sent(), `paused at ${paused.bytesTransferred}, after ${sent()} was heard of`);
    const before = events.length;
    await resume(slow);
    check((await until(() => finished(slow))).state === 'COMPLETED', 'a resumed upload did not complete');
    const after = events.slice(before).filter((event) => event.type === 'progress' && event.id === slow);
    check(after.length > 0 && after.every((event) => 'sizeBytes' in event && event.sizeBytes === done.sizeBytes), `heard after the pause: ${JSON.stringify(after)}`);
    await remove(slow);
    check((await getJob(slow)) === null, 'a completed job was not removed');

    // e2e/lib.sh has a server next door that always says 503: one more attempt, and then the end of it.
    const busy = endpoint.replace(':18091', ':18092');
    const lost = await enqueue({ sourceUri: source, endpoint: busy, contentType: 'text/plain', maxAttempts: 2 });
    const heard = (type: 'stateChanged' | 'failed', state: UploadJob['state']) => until(async () => {
      const found = events.find((event) => event.type === type && event.job.id === lost && event.job.state === state);
      return found && 'job' in found ? found.job : null;
    });
    const waiting = await heard('stateChanged', 'RETRY_WAIT');
    checkJob(waiting, { attemptCount: 1, errorClass: 'TRANSIENT', groupId: null, bytesTransferred: 0, serverOffset: 0, completedAt: null });
    check(typeof waiting.nextAttemptAt === 'number' && waiting.nextAttemptAt > waiting.createdAt, `tries again at ${waiting.nextAttemptAt}`);
    check(Object.keys(waiting.metadata).length === 0, `metadata nobody gave: ${JSON.stringify(waiting.metadata)}`);
    checkJob(await heard('failed', 'FAILED'), { errorClass: 'TRANSIENT', nextAttemptAt: null });

    const ids = (await getJobs()).map((job) => job.id).filter((one) => [id, other, lost].includes(one));
    check(ids.join() === [lost, other, id].join(), 'getJobs left one out, or not the newest first');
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

    const wrongly = [{ networkPolicy: 'WIFI' }, { metadata: { 'a b': 'c' } }, { metadata: { a: 1 } }] as unknown as Partial<UploadRequest>[];
    for (const change of wrongly) {
      const refusal = await enqueue({ ...request, ...change }).then(() => null, (error) => error);
      check(refusal?.code === 'E_REQUEST', `${JSON.stringify(change)} was answered with ${refusal?.code}: ${refusal?.message}`);
    }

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

const text = (value: unknown) => typeof value === 'string';
const count = (value: unknown) => Number.isInteger(value) && (value as number) >= 0;
const or = (is: (value: unknown) => boolean) => (value: unknown) => value === null || is(value);

/** What src/types.ts promises of a job. TypeScript keeps this list whole, and nobody but this looks at what iOS sends. */
const promised: Record<keyof UploadJob, (value: unknown) => boolean> = {
  id: text, groupId: or(text), sourceUri: text, sourceKind: (value) => value === 'FILE', sizeBytes: count, contentType: text, endpoint: text,
  metadata: (value) => typeof value === 'object' && value !== null, state: text, blockReason: or(text), errorClass: or(text),
  errorDetail: or(text), bytesTransferred: count, serverOffset: count, attemptCount: count, nextAttemptAt: or(count), createdAt: count,
  updatedAt: count, completedAt: or(count),
};

function checkJob(job: UploadJob, expected: Partial<UploadJob>): void {
  const keys = Object.keys(promised) as (keyof UploadJob)[];
  for (const key of keys) check(promised[key](job[key]), `${job.state}: ${key} is ${JSON.stringify(job[key])}`);
  for (const key of Object.keys(job)) check(key in promised, `${key} is not in types.ts`);
  for (const key of Object.keys(expected) as (keyof UploadJob)[]) {
    check(job[key] === expected[key], `${job.state}: ${key} is ${JSON.stringify(job[key])}, not ${JSON.stringify(expected[key])}`);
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
