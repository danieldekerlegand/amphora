import React, { useEffect, useState } from 'react';
import { Alert, Platform, StatusBar, useColorScheme } from 'react-native';
import { SafeAreaProvider } from 'react-native-safe-area-context';
import { useDemo } from './src/demo';
import { runE2e, type E2eProps } from './src/e2e';
import { pickFile, type Picked } from './src/pick';
import { Details } from './src/screens/Details';
import { NewUpload } from './src/screens/NewUpload';
import { Queue } from './src/screens/Queue';
import { useUploads, type Uploads } from './src/useUploads';

/** `demo` names a screen to show with made-up uploads: queue, details, new or empty. */
type Props = Partial<E2eProps> & { demo?: string };

// What a tusd on the developer's own machine is called from an emulator, and from a simulator.
const localServer = `http://${Platform.OS === 'android' ? '10.0.2.2' : 'localhost'}:8080/files/`;

export default function App({ source, endpoint, demo }: Props) {
  useEffect(() => {
    if (source && endpoint) runE2e({ source, endpoint });
  }, [source, endpoint]);
  return demo ? <Demo screen={demo} /> : <Live />;
}

function Live() {
  return <Screens uploads={useUploads()} />;
}

function Demo({ screen }: { screen: string }) {
  const uploads = useDemo();
  return (
    <Screens uploads={screen === 'empty' ? { ...uploads, jobs: [] } : uploads} open={screen === 'details' ? '0' : undefined}
      file={screen === 'new' ? { uri: 'file:///demo', name: 'Lighthouse interview, take 4.mov', contentType: 'video/quicktime', size: 3_260_000_000 } : undefined} />
  );
}

function Screens({ uploads, open, file }: { uploads: Uploads; open?: string; file?: Picked }) {
  const [openId, setOpenId] = useState<string | null>(open ?? null);
  const [picked, setPicked] = useState<Picked | null>(file ?? null);
  const [server, setServer] = useState(localServer);
  const job = uploads.jobs?.find(({ id }) => id === openId);
  const add = () => pickFile().then(setPicked, () => Alert.alert('That file cannot be opened', 'Choose another one, or try again.'));
  return (
    <SafeAreaProvider>
      <StatusBar barStyle={useColorScheme() === 'dark' ? 'light-content' : 'dark-content'} backgroundColor="transparent" translucent />
      <Queue uploads={uploads} onOpen={setOpenId} onAdd={add} />
      {job && <Details job={job} uploads={uploads} onClose={() => setOpenId(null)} />}
      {picked && <NewUpload file={picked} server={server} onServer={setServer} onClose={() => setPicked(null)} />}
    </SafeAreaProvider>
  );
}
