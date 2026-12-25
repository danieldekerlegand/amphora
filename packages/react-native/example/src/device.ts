import { createContext } from 'react';

/** What the app's native half says at launch, for the evidence. JavaScript cannot find all of it out on iOS. */
export interface Device { model: string; system: string; build: string; app: string }

export const DeviceContext = createContext<Device | undefined>(undefined);
