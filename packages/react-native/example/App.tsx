import React, { useEffect, useRef, useState } from 'react';
import { Alert, Platform, StatusBar, useColorScheme } from 'react-native';
import { SafeAreaProvider } from 'react-native-safe-area-context';
import { useDemo } from './src/demo';
import { runE2e, type E2eProps } from './src/e2e';
import type { UploadJob } from '@amphora/react-native';
import { DeviceContext, type Device } from './src/device';
import { giveBack, pickFile, type Picked } from './src/pick';
import { Details } from './src/screens/Details';
import { NewUpload } from './src/screens/NewUpload';
import { Queue } from './src/screens/Queue';
import { nameOf, tell } from './src/ui/words';
import { useUploads, type Uploads } from './src/useUploads';

/** `demo` names a screen to show with made-up uploads: queue, long, loading, empty, new, or one of `shown`. `again` then taps "Upload again". */
type Props = Partial<E2eProps> & { demo?: string; device?: Device };

// What a tusd on the developer's own machine is called from an emulator, and from a simulator.
const localServer = `http://${Platform.OS === 'android' ? '10.0.2.2' : 'localhost'}:8080/files/`;

const shown: Record<string, string> = { details: '0', waiting: '2', failed: '4', done: '5', again: '6' };

export default function App({ source, endpoint, demo, device }: Props) {
  useEffect(() => {
    if (source && endpoint) runE2e({ source, endpoint });
  }, [source, endpoint]);
  return <DeviceContext.Provider value={device}>{demo ? <Demo screen={demo} /> : <Live tidies={!source} />}</DeviceContext.Provider>;
}

/** `tidies` is off while e2e.ts uploads one file several times over. */
function Live({ tidies }: { tidies: boolean }) {
  return <Screens uploads={useUploads(tidies)} />;
}

function Demo({ screen }: { screen: string }) {
  const uploads = useDemo(screen);
  return (
    <Screens uploads={uploads} open={shown[screen]} taps={screen === 'again'}
      file={screen === 'new' ? { uri: 'file:///demo', name: 'Lighthouse interview, take 4.mov', contentType: 'video/quicktime', size: 3_260_000_000 } : undefined} />
  );
}

function Screens({ uploads, open, file, taps = false }: { uploads: Uploads; open?: string; file?: Picked; taps?: boolean }) {
  const [openId, setOpenId] = useState<string | null>(open ?? null);
  const [picked, setPicked] = useState<Picked | null>(file ?? null);
  const [server, setServer] = useState(file ? 'https://uploads.example.com/files/' : localServer);
  const [leaving, setLeaving] = useState<string | null>(null);
  const after = useRef<(() => void) | undefined>(undefined);
  const leave = (sheet: string, then: () => void) => {
    if (Platform.OS !== 'ios') return then();
    after.current = then;
    setLeaving(sheet);
  };
  const gone = () => {
    setLeaving(null);
    after.current?.();
    after.current = undefined;
  };
  const job = uploads.jobs?.find(({ id }) => id === openId);
  const dark = useColorScheme() === 'dark';
  const sheet = Boolean(job || picked) && !leaving; // on iOS it leaves a strip of black under the clock
  const add = () => pickFile().then(setPicked, () => Alert.alert('That file cannot be opened', 'Choose another one, or try again.'));
  const renew = (old: UploadJob) => {
    if (tell(old, uploads.now).renew === 'choose') return add();
    setPicked({ uri: old.sourceUri, name: nameOf(old), contentType: old.contentType, size: old.sizeBytes });
  };
  const closeDetails = (next?: () => void) => leave(openId!, () => { setOpenId(null); next?.(); });
  useEffect(() => {
    if (!taps) return;
    const timer = setTimeout(() => closeDetails(() => renew(job!)), 1500);
    return () => clearTimeout(timer);
  }, [taps]); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <SafeAreaProvider>
      <StatusBar barStyle={dark || (sheet && Platform.OS === 'ios') ? 'light-content' : 'dark-content'} backgroundColor="transparent" translucent />
      <Queue uploads={uploads} onOpen={setOpenId} onAdd={add} onRenew={renew} />
      {job && <Details job={job} uploads={uploads} onRenew={renew} onAdd={add} onClose={closeDetails} visible={leaving !== job.id} onGone={gone} />}
      {picked && <NewUpload file={picked} server={server} network={uploads.conditions?.network} onServer={setServer} visible={leaving !== picked.uri} onGone={gone}
        onClose={(left) => leave(picked.uri, () => { setPicked(null); if (left && !file) giveBack(picked.uri); })} />}
    </SafeAreaProvider>
  );
}
