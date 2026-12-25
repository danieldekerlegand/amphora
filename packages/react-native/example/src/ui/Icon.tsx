import React from 'react';
import Svg, { Path } from 'react-native-svg';

const line = {
  pause: 'M9 6v12M15 6v12', play: 'M8.5 5.8v12.4L18.5 12z', retry: 'M19 12a7 7 0 1 1-2.2-5.1M19 4v4h-4',
  close: 'M7 7l10 10M17 7L7 17', add: 'M12 5v14M5 12h14', check: 'M5.5 12.5l4.2 4.2L18.5 8', more: 'M9.5 6l6 6-6 6',
  wifi: 'M4 9.5a12 12 0 0 1 16 0M6.8 12.8a7.8 7.8 0 0 1 10.4 0M9.6 16a3.8 3.8 0 0 1 4.8 0M12 19h.01',
  cell: 'M6 18v-3M10 18v-6M14 18V9M18 18V6', offline: 'M4 9.5a12 12 0 0 1 4-2.4M12 6.5a12 12 0 0 1 8 3M9.6 16a3.8 3.8 0 0 1 4.8 0M12 19h.01M5 4l14 16',
  disk: 'M5 13.5h14M7 5.5h10l2.5 8v4a1.5 1.5 0 0 1-1.5 1.5H6A1.5 1.5 0 0 1 4.5 17.5v-4zM16 16.3h.01',
  alert: 'M12 5.5v8M12 18h.01', canceled: 'M12 4.5a7.5 7.5 0 1 0 0 15a7.5 7.5 0 0 0 0-15M6.8 6.8l10.4 10.4', clock: 'M12 7v5l3.2 2', plug: 'M9 4v4M15 4v4M7 8h10v3a5 5 0 0 1-10 0zM12 16v4',
  share: 'M12 15V4M8 7.5L12 3.5l4 4M6 11.5v7a1.5 1.5 0 0 0 1.5 1.5h9a1.5 1.5 0 0 0 1.5-1.5v-7',
  video: 'M4.5 7.5h10v9h-10zM14.5 11l5-2.8v7.6l-5-2.8', image: 'M4.5 5.5h15v13h-15zM5 16l4.5-4.5 3.5 3.5 2-2 4 4M15 9.5h.01',
  sound: 'M9 17V6.5l9-2V15M9 17a2.2 2.2 0 1 1-4.4 0A2.2 2.2 0 0 1 9 17zM18 15a2.2 2.2 0 1 1-4.4 0A2.2 2.2 0 0 1 18 15z',
  file: 'M7 3.5h6.5L18 8v12.5H7zM13.5 3.5V8H18', archive: 'M4.5 5h15v4h-15zM6 9v10h12V9M10 12.5h4',
} as const;
export type IconName = keyof typeof line;

export function Icon({ name, color, size = 24 }: { name: IconName; color: string; size?: number }) {
  return (
    <Svg width={size} height={size} viewBox="0 0 24 24">
      <Path d={line[name]} stroke={color} strokeWidth={name === 'pause' || name === 'alert' ? 2.6 : 1.8} fill={name === 'play' ? color : 'none'} strokeLinecap="round" strokeLinejoin="round" />
    </Svg>
  );
}

export function fileIcon(contentType: string): IconName {
  if (contentType.startsWith('video/')) return 'video';
  if (contentType.startsWith('image/')) return 'image';
  if (contentType.startsWith('audio/')) return 'sound';
  return /zip|tar|compressed/.test(contentType) ? 'archive' : 'file';
}
