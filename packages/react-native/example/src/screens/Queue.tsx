import React from 'react';
import { Pressable, ScrollView, StyleSheet, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import type { UploadJob } from '@amphora/react-native';
import type { Uploads } from '../useUploads';
import { fileIcon, Icon, type IconName } from '../ui/Icon';
import { Button, Card, Fade, Label, Line, Ring, RoundButton, SmallButton } from '../ui/parts';
import { space, useTheme } from '../ui/theme';
import { Vessel } from '../ui/Vessel';
import { fraction, isRenewed, nameOf, networkWords, overview, percent, shortName, size, tell, timeLeft, type Group } from '../ui/words';

const groups: [string, ...Group[]][] = [['Needs you', 'attention'], ['Uploading', 'moving'], ['On hold', 'waiting', 'paused'], ['Recent', 'finished']];
const mainLabel = { pause: 'Pause', resume: 'Resume' };
const mainIcon = { pause: 'pause', resume: 'play' } as const;

export function Queue({ uploads, onOpen, onAdd, onRenew }: {
  uploads: Uploads; onOpen: (id: string) => void; onAdd: () => void; onRenew: (job: UploadJob) => void;
}) {
  const theme = useTheme();
  const edge = useSafeAreaInsets();
  const { jobs, now } = uploads;
  const groupOf = (job: UploadJob) => {
    const { group } = tell(job, now);
    return group === 'attention' && isRenewed(job, jobs!) ? 'finished' : group;
  };
  return (
    <View style={[styles.fill, { backgroundColor: theme.page }]}>
      <ScrollView contentContainerStyle={[styles.content, { paddingTop: edge.top + space.l, paddingBottom: edge.bottom + 108 }, jobs?.length === 0 && styles.whole]}>
        <Label kind="title" accessibilityRole="header">Uploads</Label>
        {uploads.problem && <Label color="bad">{uploads.problem}</Label>}
        {jobs === null && !uploads.problem && <Loading />}
        {jobs !== null && jobs.length === 0 && <Empty />}
        {jobs !== null && <Summary jobs={jobs} uploads={uploads} />}
        {groups.map(([title, ...kinds]) => {
          const members = kinds.flatMap((kind) => (jobs ?? []).filter((job) => groupOf(job) === kind));
          return members.length > 0 && (
            <View key={title} style={styles.group}>
              <Label kind="smallStrong" color="quiet" accessibilityRole="header" style={styles.groupTitle}>{title}</Label>
              <Card>
                {members.map((job, index) => (
                  <View key={job.id}>
                    {index > 0 && <Line inset={76} />}
                    <Row job={job} uploads={uploads} onOpen={() => onOpen(job.id)} onRenew={onRenew} />
                  </View>
                ))}
              </Card>
            </View>
          );
        })}
      </ScrollView>
      <View style={[styles.bottom, { paddingBottom: Math.max(edge.bottom - space.s, space.m), backgroundColor: theme.page }]}>
        <View style={styles.above} pointerEvents="none"><Fade height={space.xxl} /></View>
        <Button label="Add a file" icon="add" onPress={onAdd} />
      </View>
    </View>
  );
}

function Summary({ jobs, uploads }: { jobs: UploadJob[]; uploads: Uploads }) {
  const theme = useTheme();
  const { conditions, speeds, now } = uploads;
  const all = overview(jobs, speeds, now);
  const blockedBy = (...reasons: UploadJob['blockReason'][]) => jobs.filter((job) => job.state === 'BLOCKED' && reasons.includes(job.blockReason)).length;
  const [offWifi, noSpace] = [blockedBy('NETWORK_DISALLOWED'), blockedBy('STORAGE_LOW', 'REMAINDER_STAGING_DENIED')];
  return (
    <Card>
      {all && (
        <View style={styles.summary} accessible accessibilityLabel={[all.headline, all.detail, all.rest].filter(Boolean).join(', ')}>
          <View style={styles.words}>
            <Label kind="number">{all.headline}</Label>
            <Label kind="body" color="quiet">{all.detail}</Label>
            {all.rest && <Label kind="small" color="quiet">{all.rest}</Label>}
          </View>
          <Vessel share={all.share} tone={all.tone} theme={theme} height={80} />
        </View>
      )}
      {conditions && (
        <>
          {all && <Line />}
          <View style={styles.conditions}>
            <Fact icon={({ UNMETERED: 'wifi', METERED: 'cell', LOW_DATA: 'cell', UNAVAILABLE: 'offline' } as const)[conditions.network]}
              text={networkWords[conditions.network]} inTheWay={offWifi > 0 ? `${offWifi} waiting for Wi-Fi` : blockedBy('NETWORK_UNAVAILABLE') > 0 ? 'Waiting for a connection' : null} />
            <View style={{ width: StyleSheet.hairlineWidth, backgroundColor: theme.line }} />
            <Fact icon="disk" text={`${size(conditions.freeBytes)} free`} inTheWay={noSpace > 0 ? `${noSpace} ${noSpace === 1 ? 'needs' : 'need'} more` : null} />
          </View>
        </>
      )}
    </Card>
  );
}

/** `inTheWay`: what is waiting for it, if anything. */
function Fact({ icon, text, inTheWay }: { icon: IconName; text: string; inTheWay: string | null }) {
  const theme = useTheme();
  return (
    <View style={styles.fact}>
      <Icon name={icon} color={inTheWay ? theme.wait : theme.quiet} size={20} />
      <View>
        <Label kind="smallStrong">{text}</Label>
        {inTheWay && <Label kind="small" color="wait">{inTheWay}</Label>}
      </View>
    </View>
  );
}

function Row({ job, uploads, onOpen, onRenew }: { job: UploadJob; uploads: Uploads; onOpen: () => void; onRenew: (job: UploadJob) => void }) {
  const theme = useTheme();
  const { short, group, tone, main, renew, opens, open } = tell(job, uploads.now, uploads.conditions);
  const speed = uploads.speeds[job.id];
  const uploading = job.state === 'UPLOADING';
  const started = `${percent(job)}% of ${size(job.sizeBytes)}`;
  const reason = uploading ? null : short;
  const detail = uploading ? `${started}${speed ? ` · ${timeLeft((job.sizeBytes - job.bytesTransferred) / speed)}` : ''}`
    : job.state === 'CANCELED' ? null : group === 'finished' ? size(job.sizeBytes) : tone === 'bad' ? null : `${percent(job)}%`;
  const name = nameOf(job);
  const icon = tone === 'bad' ? 'alert' : job.state === 'COMPLETED' ? 'check' : job.state === 'CANCELED' ? 'canceled' : fileIcon(job.contentType);
  return (
    <View style={styles.row}>
      <Pressable style={({ pressed }) => [styles.open, { opacity: pressed ? 0.6 : 1 }]} onPress={onOpen}
        accessibilityRole="button" accessibilityLabel={[name, uploading && 'uploading', reason, detail].filter(Boolean).join(', ')}>
        <Ring share={group === 'finished' || tone === 'bad' ? null : fraction(job)} tone={tone} icon={icon} />
        <View style={styles.words}>
          <Label kind="strong">{shortName(name)}</Label>
          <Label kind="small" color="quiet">
            {reason && <Label kind="small" color={group === 'attention' || group === 'waiting' ? tone : 'quiet'}>{reason}</Label>}
            {reason && detail && ' · '}{detail}
          </Label>
        </View>
      </Pressable>
      {open ? <SmallButton label={open} name={`${open}: ${name}`} onPress={onOpen} />
        : main === 'retry' ? <SmallButton label="Retry" name={`Try ${name} again`} onPress={() => uploads.run(main, job.id)} />
        : main && !opens ? <RoundButton icon={mainIcon[main]} label={`${mainLabel[main]} ${name}`} onPress={() => uploads.run(main, job.id)} />
        : renew && !isRenewed(job, uploads.jobs ?? [])
          ? renew === 'choose' ? <SmallButton label="Choose" name={`Choose ${name} again`} onPress={() => onRenew(job)} />
            : <SmallButton label="Retry" name={`Upload ${name} again`} onPress={() => onRenew(job)} />
          : <Pressable style={styles.more} onPress={onOpen} accessibilityElementsHidden importantForAccessibility="no"><Icon name="more" color={theme.quiet} size={18} /></Pressable>}
    </View>
  );
}

/** The registry answers within a moment. As tall as what most often follows, so that nothing jumps. */
function Loading() {
  const theme = useTheme();
  const bar = (width: number, height: number, room = height) => (
    <View style={{ height: room, justifyContent: 'center' }}><View style={{ width, height, borderRadius: height / 2, backgroundColor: theme.line }} /></View>
  );
  return (
    <View accessible accessibilityLabel="Looking for your uploads" style={styles.loading}>
      <Card>
        <View style={styles.summary}>
          <View style={styles.words}>{bar(150, 24, 34)}{bar(200, 14, 23)}{bar(170, 12, 19)}</View>
          <Vessel share={0} tone="quiet" theme={theme} height={80} />
        </View>
        <Line />
        <View style={styles.conditions}>
          <View style={styles.fact}>{bar(84, 12, 20)}</View>
          <View style={{ width: StyleSheet.hairlineWidth, backgroundColor: theme.line }} />
          <View style={styles.fact}>{bar(84, 12, 20)}</View>
        </View>
      </Card>
      <View style={styles.group}>
        <View style={styles.groupTitle}>{bar(72, 12, 19)}</View>
        <Card>
          {[190, 160, 200].map((width, index) => (
            <View key={width}>
              {index > 0 && <Line inset={76} />}
              <View style={styles.open}>{bar(48, 48)}<View style={styles.words}>{bar(width, 14, 22)}{bar(width - 60, 12, 19)}</View></View>
            </View>
          ))}
        </Card>
      </View>
    </View>
  );
}

function Empty() {
  return (
    <View style={styles.empty}>
      <Vessel share={0} tone="accent" theme={useTheme()} height={190} />
      <Label kind="heading">Add your first file</Label>
      <Label color="quiet" style={styles.centered}>Close the app or lose the signal. It picks up where it stopped.</Label>
    </View>
  );
}

const styles = StyleSheet.create({
  fill: { flex: 1 },
  content: { paddingHorizontal: space.l, gap: space.l },
  whole: { flexGrow: 1 },
  group: { gap: space.s },
  groupTitle: { marginLeft: space.l },
  summary: { flexDirection: 'row', alignItems: 'center', gap: space.l, paddingHorizontal: space.l + space.xs, paddingVertical: space.s },
  loading: { gap: space.l },
  conditions: { flexDirection: 'row' },
  fact: { flex: 1, flexDirection: 'row', gap: space.s, alignItems: 'center', justifyContent: 'center', padding: space.m },
  row: { flexDirection: 'row', alignItems: 'center', paddingRight: space.l, gap: space.s },
  open: { flex: 1, flexDirection: 'row', alignItems: 'center', gap: space.m, paddingLeft: space.l, paddingVertical: 10 },
  more: { height: 48, justifyContent: 'center', paddingLeft: space.s },
  words: { flex: 1, gap: 2 },
  empty: { flex: 1, justifyContent: 'center', alignItems: 'center', gap: space.m, paddingVertical: space.xxl, paddingHorizontal: space.xl },
  centered: { textAlign: 'center' },
  bottom: { position: 'absolute', left: 0, right: 0, bottom: 0, paddingTop: space.m, paddingHorizontal: space.l },
  above: { position: 'absolute', left: 0, right: 0, top: -space.xxl, height: space.xxl },
});
