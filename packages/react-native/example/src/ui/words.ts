import type { Conditions, UploadJob } from '@amphora/react-native';
import type { Tone } from './theme';

const units = ['bytes', 'KB', 'MB', 'GB', 'TB'];

export function size(bytes: number): string {
  let unit = 0;
  while (bytes >= 1000 && unit < units.length - 1) { bytes /= 1000; unit += 1; }
  const digits = unit < 2 || bytes >= 100 ? 0 : 1;
  return `${bytes.toFixed(digits)} ${units[unit]}`;
}

/** "about 6 min": never more exact than the guess it is. */
export function timeLeft(seconds: number): string {
  if (seconds < 45) return 'under a minute';
  if (seconds < 3600) return `about ${Math.round(seconds / 60) || 1} min`;
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.round((seconds % 3600) / 60 / 5) * 5;
  if (minutes === 60) return `about ${hours + 1} h`;
  return `about ${hours} h${minutes ? ` ${minutes} min` : ''}`;
}

export const clock = (at: number) => new Date(at).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });

export function when(at: number, now: number): string {
  const day = (time: number) => new Date(time).setHours(0, 0, 0, 0);
  const days = Math.round((day(now) - day(at)) / 86_400_000);
  if (days === 0) return clock(at);
  return days === 1 ? `Yesterday, ${clock(at)}` : new Date(at).toLocaleDateString([], { day: 'numeric', month: 'short' });
}

export function nameOf(job: UploadJob): string {
  if (job.metadata.filename) return job.metadata.filename;
  const last = job.sourceUri.split('/').pop() ?? '';
  try { return decodeURIComponent(last); } catch { return last; }
}

export const fraction = (job: UploadJob) =>
  job.state === 'COMPLETED' ? 1 : job.sizeBytes > 0 ? Math.min(job.bytesTransferred / job.sizeBytes, 1) : 0;
/** Never 100 before it is done. */
export const percent = (job: UploadJob) =>
  job.state === 'COMPLETED' ? 100 : Math.min(Math.floor(fraction(job) * 100), 99);

export type Group = 'attention' | 'moving' | 'waiting' | 'paused' | 'finished';
export type Command = 'pause' | 'resume' | 'retry' | 'cancel';

export interface Telling {
  group: Group;
  tone: Tone;
  /** For a row. */
  short: string;
  /** For the job's own page: what is going on, and whether anyone has to do something. */
  long: string;
  main?: Exclude<Command, 'cancel'>;
  /** The library is done with it. `again` is the same file once more, `choose` a file that has to be found first. */
  renew?: 'again' | 'choose';
  canCancel: boolean;
}

/** A job in the words of the person whose file it is. */
export function tell(job: UploadJob, now: number): Telling {
  const waiting = (short: string, long: string): Telling =>
    ({ group: 'waiting', tone: 'wait', short, long, main: 'pause', canCancel: true });
  const moving = (short: string, long: string): Telling =>
    ({ group: 'moving', tone: 'accent', short, long, main: 'pause', canCancel: true });
  const stuck = (short: string, long: string): Telling =>
    ({ group: 'attention', tone: 'bad', short, long, main: 'retry', canCancel: job.state !== 'FAILED' });

  switch (job.state) {
    case 'PENDING': return moving('Starting', 'It starts in a moment.');
    case 'PREPARING': return moving('Getting ready', 'Reading the file.');
    case 'CREATING': return moving('Connecting', 'Asking the server for a place to put it.');
    case 'UPLOADING': return moving('Uploading', 'You can close the app. It keeps going.');
    case 'FINALIZING': return moving('Finishing', 'Everything is sent. Waiting for the server to confirm it.');
    case 'RECOVERING': return moving('Picking up again', 'Checking how much has already arrived.');
    case 'PAUSED': return {
      group: 'paused', tone: 'quiet', short: 'Paused', long: 'It stays paused until you resume it. What was sent is kept.',
      main: 'resume', canCancel: true,
    };
    case 'RETRY_WAIT': {
      const seconds = Math.max(1, Math.ceil(((job.nextAttemptAt ?? now) - now) / 1000));
      return waiting(
        seconds < 60 ? `Trying again in ${seconds} s` : `Trying again in ${Math.round(seconds / 60)} min`,
        'The connection was lost. It continues from where it stopped, by itself.',
      );
    }
    case 'BLOCKED': return waiting(...blocked(job.blockReason));
    case 'COMPLETED': return {
      group: 'finished', tone: 'good', short: `Uploaded ${when(job.completedAt ?? job.updatedAt, now)}`,
      long: 'The whole file is on the server.', canCancel: false,
    };
    case 'CANCELED': return {
      group: 'finished', tone: 'quiet', short: 'Canceled', long: 'You canceled it. Nothing of it is kept on the server.', renew: 'again', canCancel: false,
    };
    case 'EXPIRED': return stuck('The server let go of it', 'It took too long, and the server deleted what it had. Try again to send it from the start.');
    case 'FAILED': return job.errorClass === 'SOURCE_GONE'
      ? { ...stuck(...failed(job)), main: undefined, renew: 'choose' } : stuck(...failed(job));
  }
}

function blocked(reason: UploadJob['blockReason']): [string, string] {
  switch (reason) {
    case 'NETWORK_UNAVAILABLE': return ['Waiting for a connection', 'You are offline. It continues by itself when you are back.'];
    case 'NETWORK_DISALLOWED': return ['Waiting for Wi-Fi', 'Mobile data is not used for this file. It continues by itself on Wi-Fi.'];
    case 'STORAGE_LOW':
    case 'REMAINDER_STAGING_DENIED': return ['Waiting for free space', 'This file needs some room on your phone while it uploads. Free some, and it continues by itself.'];
    case 'POWER_LOW': return ['Waiting for a charger', 'It continues by itself when your phone is charging.'];
    case 'FGS_QUOTA_EXHAUSTED': return ['Waiting for Android', 'Android limits uploads in the background to six hours a day. Open the app and it goes on.'];
    case 'CONCURRENCY_LIMIT':
    case null: return ['Waiting its turn', 'It starts when another upload is done.'];
  }
}

function failed(job: UploadJob): [string, string] {
  switch (job.errorClass) {
    case 'SOURCE_GONE': return ['The file is gone or was changed', 'It was moved, deleted or edited after you added it. Choose it again to upload it.'];
    case 'AUTH': return ['The server refused you', 'You may have to sign in again. Then try once more.'];
    case 'TRANSIENT': return ['Gave up after many tries', `It tried ${job.attemptCount} times. Check your connection and try again.`];
    case 'LOCAL': return ['Could not read the file', 'Something on your phone got in the way. Try again.'];
    case 'PROTOCOL_VERSION': return ['This server is not supported', 'It does not speak the version this app needs. Check the address.'];
    default: return ['The server did not accept it', 'It turned the file down. Check the address, then try again.'];
  }
}

export const networkWords: Record<Conditions['network'], string> = {
  UNAVAILABLE: 'Offline', LOW_DATA: 'Low Data Mode', METERED: 'Mobile data', UNMETERED: 'Wi-Fi',
};

/** Whether the same file was added again since. There is nothing left to do about the old one then. */
export const isRenewed = (job: UploadJob, jobs: UploadJob[]) =>
  jobs.some((other) => other.createdAt > job.createdAt && nameOf(other) === nameOf(job));

export interface Overview {
  headline: string;
  detail: string;
  /** What the headline leaves out. */
  rest: string | null;
  share: number;
  tone: Tone;
}

/** All of them in three lines. Says nothing that a row below contradicts. */
export function overview(jobs: UploadJob[], speeds: Record<string, number>, now: number): Overview | null {
  if (jobs.length === 0) return null;
  const told = jobs.map((job) => ({ job, ...tell(job, now) }));
  const of = (group: Group) => told.filter((one) => one.group === group && !(group === 'attention' && isRenewed(one.job, jobs))).map(({ job }) => job);
  const [moving, waiting, paused, attention] = [of('moving'), of('waiting'), of('paused'), of('attention')];
  const canceled = jobs.filter(({ state }) => state === 'CANCELED').length;
  const done = jobs.filter(({ state }) => state === 'COMPLETED').length;
  const list = (...parts: [number, string][]) => parts.filter(([count]) => count > 0).map(([count, word]) => `${count} ${word}`).join(' · ') || null;
  const needs = attention.length === 1 ? 'needs you' : 'need you';
  const share = (some: UploadJob[]) => {
    const all = some.reduce((sum, job) => sum + job.sizeBytes, 0);
    return all > 0 ? some.reduce((sum, job) => sum + job.bytesTransferred, 0) / all : 0;
  };
  if (moving.length > 0) {
    const left = moving.reduce((sum, job) => sum + job.sizeBytes - job.bytesTransferred, 0);
    // Side by side, so the slowest decides, and one whose speed is not known yet leaves it open.
    const slowest = Math.max(...moving.map((job) => (speeds[job.id] ? (job.sizeBytes - job.bytesTransferred) / speeds[job.id] : Infinity)));
    return {
      headline: `${moving.length} uploading`, detail: `${size(left)} to go${Number.isFinite(slowest) ? `, ${timeLeft(slowest)}` : ''}`,
      rest: list([waiting.length, 'waiting'], [paused.length, 'paused'], [attention.length, needs]), share: share(moving), tone: 'accent',
    };
  }
  if (attention.length > 0) return {
    headline: `${attention.length} ${needs}`, detail: 'Nothing is uploading right now',
    rest: list([waiting.length, 'waiting'], [paused.length, 'paused']), share: 0, tone: 'bad',
  };
  if (waiting.length > 0) return {
    headline: `${waiting.length} waiting`, detail: waiting.length === 1 ? 'It continues by itself' : 'They continue by themselves',
    rest: list([paused.length, 'paused']), share: share(waiting), tone: 'wait',
  };
  if (paused.length > 0) return {
    headline: `${paused.length} paused`, detail: 'Nothing is uploading right now', rest: null, share: share(paused), tone: 'quiet',
  };
  if (canceled > 0) return {
    headline: done > 0 ? `${done} uploaded` : 'Nothing uploading', detail: `${canceled} canceled`, rest: null, share: done > 0 ? 1 : 0, tone: done > 0 ? 'good' : 'quiet',
  };
  return { headline: 'All done', detail: 'Everything has arrived', rest: null, share: 1, tone: 'good' };
}
