import { useState } from 'react';
import type { UploadJob } from '@amphora/react-native';
import type { Uploads } from './useUploads';

/**
 * Made-up uploads, to look at the screens with. Only the `demo` launch property leads here, and nothing it
 * shows says anything about what the library does.
 */
export function useDemo(screen: string): Uploads {
  // The pictures are taken with 9:41 on the phone's clock.
  const [now] = useState(() => new Date().setHours(9, 41, 0, 0));
  const minutes = 60_000;
  const jobs = ([
    ['Lighthouse interview, take 3.mov', 'video/quicktime', 4_812_000_000, 0.62, 'UPLOADING', 9],
    ['Drone, north shore at dawn.mp4', 'video/mp4', 1_940_000_000, 0.18, 'UPLOADING', 7],
    ['Contact sheets, scanned.zip', 'application/zip', 612_000_000, 0.44, 'BLOCKED', 30, { blockReason: 'NETWORK_DISALLOWED' }],
    ['Ambience, harbour.wav', 'audio/wav', 318_000_000, 0.71, 'PAUSED', 41],
    ['Release forms.pdf', 'application/pdf', 8_400_000, 0, 'FAILED', 52, { errorClass: 'SOURCE_GONE' }],
    ['Portrait, Ines.dng', 'image/x-adobe-dng', 54_300_000, 1, 'COMPLETED', 75],
    ['Shot list.pdf', 'application/pdf', 1_200_000, 1, 'COMPLETED', 80],
  ] as [string, string, number, number, UploadJob['state'], number, Partial<UploadJob>?][]).map(
    ([filename, contentType, sizeBytes, share, state, age, more], index): UploadJob => ({
      id: `${index}`, groupId: null, sourceUri: `file:///${filename}`, sourceKind: 'FILE', sizeBytes, contentType, endpoint: 'https://uploads.example.com/files/', metadata: { filename }, state,
      blockReason: null, errorClass: null, errorDetail: null, bytesTransferred: Math.round(sizeBytes * share), serverOffset: Math.round(sizeBytes * share), attemptCount: 0,
      nextAttemptAt: null, createdAt: now - age * minutes, updatedAt: now - minutes, completedAt: share === 1 ? now - (age - 4) * minutes : null, ...more,
    }),
  );
  const story: [UploadJob['state'], number][] = [['PREPARING', 9], ['UPLOADING', 9], ['RETRY_WAIT', 5], ['UPLOADING', 4.6]];
  if (screen === 'long' || screen === 'again') {
    const named = (job: UploadJob, filename: string): UploadJob => ({ ...job, metadata: { filename } });
    jobs[0] = named(jobs[0], 'Interview with the lighthouse keeper and her daughter, second afternoon, camera B, take 3, uncut.mov');
    jobs[1] = { ...jobs[1], state: 'RETRY_WAIT', nextAttemptAt: now + 24_000 };
    jobs[2] = { ...jobs[2], blockReason: 'STORAGE_LOW' };
    jobs[3] = { ...jobs[3], state: 'BLOCKED', blockReason: 'POWER_LOW' };
    jobs[4] = { ...jobs[4], errorClass: 'AUTH', bytesTransferred: 5_100_000 };
    jobs[6] = { ...jobs[6], state: 'CANCELED', completedAt: null };
  }
  return {
    jobs: screen === 'empty' ? [] : screen === 'loading' ? null : jobs, now, problem: null, report: null, conditions: screen === 'loading' ? null : { network: 'METERED', freeBytes: screen === 'long' ? 212_000_000 : 41_300_000_000 },
    speeds: { 0: 5_900_000, 1: 3_100_000 },
    heard: story.map(([state, age]) => ({ at: now - age * minutes, event: { type: 'stateChanged', job: { ...jobs[0], state, nextAttemptAt: null } } })),
    run: () => undefined,
  };
}
