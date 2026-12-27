import { NativeModules, Platform } from 'react-native';
import { errorCodes, isErrorWithCode, keepLocalCopy, pick, releaseLongTermAccess } from '@react-native-documents/picker';
import { getJobs } from '@amphora/react-native';

export interface Picked { uri: string; name: string; contentType: string; size: number | null }

/** A file that can still be read after the app was closed, which is when much of an upload happens. */
export async function pickFile(): Promise<Picked | null> {
  try {
    // Android lends the file itself for as long as we ask. iOS takes it back with the app, so there the app keeps its own.
    const [file] = Platform.OS === 'android' ? await pick({ mode: 'open', requestLongTermAccess: true }) : await pick({ mode: 'import' });
    const name = file.name ?? 'Untitled';
    let uri = file.uri;
    if (Platform.OS === 'ios') {
      const [copy] = await keepLocalCopy({ files: [{ uri, fileName: name }], destination: 'documentDirectory' });
      if (copy.status === 'error') throw new Error(copy.copyError);
      uri = copy.localUri;
    }
    if (Platform.OS === 'ios') await NativeModules.KeptFiles.whenClear();
    return { uri, name, contentType: file.type ?? 'application/octet-stream', size: file.size };
  } catch (error) {
    if (isErrorWithCode(error) && error.code === errorCodes.OPERATION_CANCELED) return null;
    throw error;
  }
}

/** A canceled or failed one may be uploaded again, from the same file. */
const inUse = async () => (await getJobs()).filter((job) => job.state !== 'COMPLETED').map((job) => job.sourceUri);

/** Ends what `pickFile` began, once no upload needs the file: the loan on Android, and the app's own copy on iOS. */
export async function giveBack(uri: string): Promise<void> {
  try {
    if ((await inUse()).includes(uri)) return;
    if (Platform.OS === 'ios') await NativeModules.KeptFiles.remove(uri);
    else if (uri.startsWith('content:')) await releaseLongTermAccess([uri]);
  } catch (error) {
    console.warn(error); // The upload is over either way.
  }
}

const launchedAt = Date.now();
let gaveBack = false;

/** What an earlier run picked and never uploaded, or what was uploaded while no JavaScript ran to hear of it. Once, before anything new is picked. */
export async function giveBackTheRest(): Promise<void> {
  if (gaveBack) return;
  gaveBack = true;
  try {
    await NativeModules.KeptFiles.keepOnly(await inUse(), launchedAt);
  } catch (error) {
    console.warn(error);
  }
}
