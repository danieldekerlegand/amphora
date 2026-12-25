import { Platform } from 'react-native';
import { errorCodes, isErrorWithCode, keepLocalCopy, pick } from '@react-native-documents/picker';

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
    return { uri, name, contentType: file.type ?? 'application/octet-stream', size: file.size };
  } catch (error) {
    if (isErrorWithCode(error) && error.code === errorCodes.OPERATION_CANCELED) return null;
    throw error;
  }
}
