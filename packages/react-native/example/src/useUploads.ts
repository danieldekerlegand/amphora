import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';
import {
  addListener, allowMobileData, cancel, getConditions, getJobs, pause, ready, remove, resume, retry,
  type AmphoraEvent, type Conditions, type ReadyReport, type UploadJob,
} from '@amphora/react-native';
import { giveBack, giveBackTheRest } from './pick';
import type { Command } from './ui/words';

export interface Moment { at: number; event: AmphoraEvent }

export interface Uploads {
  jobs: UploadJob[] | null;
  conditions: Conditions | null;
  report: ReadyReport | null;
  /** Bytes a second, for the jobs that moved just now. */
  speeds: Record<string, number>;
  /** What this JavaScript has heard. What happened while the app was away is not in here. */
  heard: Moment[];
  problem: string | null;
  now: number;
  run: (command: Command, id: string) => void;
}

const commands = { pause, resume, retry, cancel, allowMobileData, remove };

/** Shows what the native side says, and passes taps on to it. It decides nothing. */
export function useUploads(tidies = true): Uploads {
  const [jobs, setJobs] = useState<UploadJob[] | null>(null);
  const [conditions, setConditions] = useState<Conditions | null>(null);
  const [report, setReport] = useState<ReadyReport | null>(null);
  const [heard, setHeard] = useState<Moment[]>([]);
  const [speeds, setSpeeds] = useState<Record<string, number>>({});
  const [problem, setProblem] = useState<string | null>(null);
  const [now, setNow] = useState(Date.now());
  const changes = useRef(0);
  const last = useRef<Record<string, { at: number; bytes: number }>>({});

  const failed = useCallback((error: Error) => {
    console.warn(error);
    setProblem('That did not work. Try again in a moment.');
  }, []);

  useEffect(() => {
    const look = () => {
      setNow(Date.now());
      getConditions().then(setConditions, () => setConditions(null)); // asked again in a second
    };
    // An event heard while the list was on its way may be newer than the list. Then it is read again.
    const read = async () => {
      let found: UploadJob[], before: number;
      do { before = changes.current; found = await getJobs(); } while (before !== changes.current);
      setJobs(found);
      setProblem(null);
    };
    // Asked every time: a launch that failed is tried again by whoever asks.
    const start = () => ready().then((found) => { setReport(found); if (tidies) giveBackTheRest(); return read(); }).catch(failed);
    const refresh = () => { look(); start(); };
    const unsubscribe = addListener((event) => {
      const at = Date.now();
      setNow(at);
      if (event.type === 'progress') {
        const before = last.current[event.id];
        last.current[event.id] = { at, bytes: event.bytesTransferred };
        if (before && at > before.at && event.bytesTransferred > before.bytes) {
          const speed = ((event.bytesTransferred - before.bytes) * 1000) / (at - before.at);
          setSpeeds((all) => ({ ...all, [event.id]: all[event.id] ? all[event.id] * 0.7 + speed * 0.3 : speed }));
        }
        setJobs((all) => all && all.map((job) => (job.id === event.id ? { ...job, bytesTransferred: event.bytesTransferred } : job)));
        return;
      }
      setHeard((all) => [...all.slice(-499), { at, event }]);
      changes.current += 1;
      if (event.type === 'completed' && tidies) giveBack(event.job.sourceUri);
      if (event.job.state !== 'UPLOADING') {
        delete last.current[event.job.id];
        setSpeeds(({ [event.job.id]: _, ...rest }) => rest);
      }
      setJobs((all) => all && [event.job, ...all.filter((job) => job.id !== event.job.id)].sort((a, b) => b.createdAt - a.createdAt));
    });
    start();
    look();
    const timer = setInterval(look, 1000);
    const state = AppState.addEventListener('change', (next) => { if (next === 'active') refresh(); });
    return () => { unsubscribe(); clearInterval(timer); state.remove(); };
  }, [failed, tidies]);

  const run = useCallback((command: Command, id: string) => {
    const source = jobs?.find((job) => job.id === id)?.sourceUri;
    commands[command](id).then(() => {
      setProblem(null);
      if (command !== 'remove') return;
      changes.current += 1; // a list on its way may still have it
      setJobs((all) => all && all.filter((job) => job.id !== id)); // no event says so
      if (source) giveBack(source);
    }, failed);
  }, [failed, jobs]);
  return { jobs, conditions, report, speeds, heard, problem, now, run };
}
