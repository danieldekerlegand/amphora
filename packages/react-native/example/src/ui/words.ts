import { Platform } from 'react-native';
import type { Conditions, UploadJob } from '@amphora/react-native';
import type { Tone } from './theme';

const units = ['bytes', 'KB', 'MB', 'GB', 'TB'];

export function size(bytes: number): string {
  let unit = 0;
  while (bytes >= 1000 && unit < units.length - 1) { bytes /= 1000; unit += 1; }
  const digits = unit < 2 || bytes >= 100 ? 0 : 1;
  return `${bytes.toFixed(digits)}\u00a0${units[unit]}`; // a number and its unit stay on one line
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

/**
 * A long name, cut between words, with its end: that is what tells take 3 from take 4. The last two words stay on one
 * line where they are short, so that ".mov" is never alone on it, and so do "take" and its number.
 */
export function shortName(name: string, most = 44): string {
  let shown = name;
  if (name.length > most) {
    const words = name.split(' ');
    let end = words.pop()!, start = '';
    while (words.length > 1 && end.length + words[words.length - 1].length < most * 0.65) end = `${words.pop()} ${end}`;
    while (words.length > 0 && start.length + words[0].length + end.length + 3 <= most) start += `${words.shift()} `;
    shown = start ? `${start}… ${end}` : `${name.slice(0, most / 2)}…${name.slice(1 - most / 2)}`; // one long word
  }
  return shown.replace(/ (?=\d)/g, '\u00a0').replace(/ (\S+) (\S+)$/, (all, a: string, b: string) => (a.length + b.length < 16 ? ` ${a}\u00a0${b}` : all));
}

/** Who a server is, for a person. */
export function serverName(address: string): string {
  const host = /^https?:\/\/([^\s/:]+)/.exec(address)?.[1] ?? address;
  return ['10.0.2.2', 'localhost', '127.0.0.1'].includes(host) ? 'Your own computer' : host;
}

export const fraction = (job: UploadJob) =>
  job.state === 'COMPLETED' ? 1 : job.sizeBytes > 0 ? Math.min(job.bytesTransferred / job.sizeBytes, 1) : 0;
/** Never 100 before it is done. */
export const percent = (job: UploadJob) =>
  job.state === 'COMPLETED' ? 100 : Math.min(Math.floor(fraction(job) * 100), 99);

export type Group = 'attention' | 'moving' | 'waiting' | 'paused' | 'finished';
export type Command = 'pause' | 'resume' | 'retry' | 'cancel' | 'allowMobileData' | 'remove';

export interface Telling {
  group: Group;
  tone: Tone;
  /** For a row. */
  short: string;
  /** For the job's own page: what is going on, and whether anyone has to do something. */
  long: string;
  main?: 'pause' | 'resume' | 'retry';
  /** What the person can do about the thing it waits for. */
  way?: 'mobile' | 'space';
  /** Nothing worth doing with one tap: it goes on by itself, or would end the same way again. The row leads to the whole story. */
  opens?: boolean;
  /** For the button that leads there. */
  open?: string;
  /** The library is done with it. `again` is the same file once more, `choose` a file that has to be found first. */
  renew?: 'again' | 'choose';
  canCancel: boolean;
  canRemove?: boolean;
}

/** A job in the words of the person whose file it is. */
export function tell(job: UploadJob, now: number, conditions?: Conditions | null): Telling {
  const waiting = (short: string, long: string): Telling =>
    ({ group: 'waiting', tone: 'wait', short, long, main: 'pause', opens: true, canCancel: true });
  const moving = (short: string, long: string): Telling =>
    ({ group: 'moving', tone: 'accent', short, long, main: 'pause', canCancel: true });
  const stuck = (short: string, long: string): Telling =>
    ({ group: 'attention', tone: 'bad', short, long, main: 'retry', canCancel: false, canRemove: true });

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
    case 'BLOCKED': return ['STORAGE_LOW', 'REMAINDER_STAGING_DENIED'].includes(job.blockReason ?? '')
      ? { ...waiting(...blocked(job, conditions)), group: 'attention', way: 'space', open: 'Free up' }
      : { ...waiting(...blocked(job, conditions)), way: job.blockReason === 'NETWORK_DISALLOWED' && conditions?.network !== 'LOW_DATA' ? 'mobile' : undefined };
    case 'COMPLETED': return {
      group: 'finished', tone: 'good', short: `Uploaded ${when(job.completedAt ?? job.updatedAt, now)}`,
      long: `${size(job.sizeBytes)}${job.completedAt ? ` in ${took(job.completedAt - job.createdAt)}` : ''}`, canCancel: false, canRemove: true,
    };
    case 'CANCELED': return {
      group: 'finished', tone: 'quiet', short: `Canceled ${when(job.updatedAt, now)}`, long: 'You canceled it. Nothing of it is kept on the server.', renew: 'again', canCancel: false, canRemove: true,
    };
    case 'EXPIRED': return stuck('The server let go of it', 'It took too long, and the server deleted what it had. Try again to send it from the start.');
    case 'FAILED': return job.errorClass === 'SOURCE_GONE'
      ? { ...stuck(...failed(job)), main: undefined, renew: 'choose' } : { ...stuck(...failed(job)), ...(job.errorClass !== 'TRANSIENT' && { opens: true, open: job.errorClass === 'AUTH' ? 'See how' : 'See why' }) };
  }
}

function took(milliseconds: number): string {
  const seconds = Math.max(1, Math.round(milliseconds / 1000));
  if (seconds < 60) return `${seconds} s`;
  const minutes = Math.round(seconds / 60);
  return minutes < 60 ? `${minutes} min` : `${Math.floor(minutes / 60)} h${minutes % 60 ? ` ${minutes % 60} min` : ''}`;
}

function blocked(job: UploadJob, conditions?: Conditions | null): [string, string] {
  switch (job.blockReason) {
    case 'NETWORK_UNAVAILABLE': return ['Waiting for a connection', 'You are offline. It continues by itself when you are back.'];
    case 'NETWORK_DISALLOWED': return ['Waiting for Wi-Fi', 'Mobile data is not used for this file. It continues by itself on Wi-Fi.'];
    case 'STORAGE_LOW':
    case 'REMAINDER_STAGING_DENIED': {
      // What is copied is the whole file, or on iOS what is left of it.
      const copy = job.blockReason === 'STORAGE_LOW' ? job.sizeBytes : job.sizeBytes - job.bytesTransferred;
      // Amphora leaves an iPhone this much to live on.
      const spare = Platform.OS === 'ios' ? 512 * 1024 * 1024 : 0;
      const missing = conditions ? copy + spare - conditions.freeBytes : 0;
      return missing > 0
        ? [`Free up ${size(missing)}`, `Your phone keeps a copy of this file while it uploads, ${size(copy)}${spare ? `, and has to have ${size(spare)} left over` : ''}. Free up ${size(missing)}, and it continues by itself.`]
        : ['Waiting for free space', 'Your phone keeps a copy of this file while it uploads. Free some space, and it continues by itself.'];
    }
    case 'POWER_LOW': return ['Waiting for a charger', 'It continues by itself when your phone is charging.'];
    case 'FGS_QUOTA_EXHAUSTED': return ['Waiting for Android', 'Android limits uploads in the background to six hours a day. Open the app and it goes on.'];
    case 'CONCURRENCY_LIMIT':
    case null: return ['Waiting its turn', 'It starts when another upload is done.'];
  }
}

function failed(job: UploadJob): [string, string] {
  switch (job.errorClass) {
    case 'SOURCE_GONE': return ['File moved or changed', 'It was moved, deleted or edited after you added it. Choose it again to upload it.'];
    case 'AUTH': return ['Sign-in needed', 'The server didn’t let you in, because your sign-in ran out. Sign in where you got it, then try again.'];
    case 'TRANSIENT': return ['The server isn’t responding', `It tried ${job.attemptCount} times. Try again later, or check that the server is up.`];
    case 'LOCAL': return ['Could not read the file', 'Something on your phone got in the way. Try again.'];
    case 'PROTOCOL_VERSION': return ['This server can’t take uploads', 'It does not work with this app. Check that the address is right.'];
    default: return ['The server didn’t accept this file', 'It may be too big or of a kind the server does not take. Check the server, then try again.'];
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
  // How many wait for Wi-Fi is said right below, next to the network.
  const otherwise = waiting.filter(({ blockReason }) => blockReason !== 'NETWORK_DISALLOWED');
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
      rest: list([otherwise.length, 'waiting'], [paused.length, 'paused'], [attention.length, needs]), share: share(moving), tone: 'accent',
    };
  }
  if (attention.length > 0) return {
    headline: `${attention.length} ${needs}`, detail: 'Nothing is uploading right now',
    rest: list([otherwise.length, 'waiting'], [paused.length, 'paused']), share: 0, tone: 'bad',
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
