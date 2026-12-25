import React from 'react';
import { Pressable, ScrollView, StyleSheet, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import type { UploadJob } from '@amphora/react-native';
import type { Uploads } from '../useUploads';
import { fileIcon, Icon, type IconName } from '../ui/Icon';
import { Button, Card, Label, Line, Ring, RoundButton } from '../ui/parts';
import { space, useTheme } from '../ui/theme';
import { Vessel } from '../ui/Vessel';
import { fraction, nameOf, networkWords, percent, size, tell, timeLeft, type Group } from '../ui/words';

const groups: [Group, string][] = [['attention', 'Needs you'], ['moving', 'Uploading'], ['waiting', 'Waiting'], ['finished', 'Finished']];
const mainLabel = { pause: 'Pause', resume: 'Resume', retry: 'Try again' };
const mainIcon = { pause: 'pause', resume: 'play', retry: 'retry' } as const;

export function Queue({ uploads, onOpen, onAdd }: { uploads: Uploads; onOpen: (id: string) => void; onAdd: () => void }) {
  const theme = useTheme();
  const edge = useSafeAreaInsets();
  const { jobs, now } = uploads;
  const inGroup = (group: Group) => (jobs ?? []).filter((job) => tell(job, now).group === group);
  return (
    <View style={[styles.fill, { backgroundColor: theme.page }]}>
      <ScrollView contentContainerStyle={[styles.content, { paddingTop: edge.top + space.l, paddingBottom: edge.bottom + 108 }]}>
        <Label kind="title" accessibilityRole="header">Uploads</Label>
        {uploads.problem && <Label color="bad">{uploads.problem}</Label>}
        {jobs !== null && jobs.length === 0 && <Empty />}
        {jobs !== null && <Summary jobs={jobs} uploads={uploads} />}
        {groups.map(([group, title]) => {
          const members = inGroup(group);
          return members.length > 0 && (
            <View key={group} style={styles.group}>
              <Label kind="smallStrong" color="quiet" accessibilityRole="header" style={styles.groupTitle}>{title}</Label>
              <Card>
                {members.map((job, index) => (
                  <View key={job.id}>
                    {index > 0 && <Line inset={76} />}
                    <Row job={job} uploads={uploads} onOpen={() => onOpen(job.id)} />
                  </View>
                ))}
              </Card>
            </View>
          );
        })}
      </ScrollView>
      <View style={[styles.bottom, { paddingBottom: edge.bottom + space.m, backgroundColor: theme.page, borderColor: theme.line }]}>
        <Button label="Add a file" icon="add" onPress={onAdd} />
      </View>
    </View>
  );
}

function Summary({ jobs, uploads }: { jobs: UploadJob[]; uploads: Uploads }) {
  const theme = useTheme();
  const { conditions, speeds, now } = uploads;
  const told = jobs.map((job) => ({ job, ...tell(job, now) }));
  const moving = told.filter(({ group }) => group === 'moving').map(({ job }) => job);
  const waiting = told.filter(({ group }) => group === 'waiting').length;
  const left = moving.reduce((sum, job) => sum + job.sizeBytes - job.bytesTransferred, 0);
  const speed = moving.reduce((sum, job) => sum + (speeds[job.id] ?? 0), 0);
  const headline = moving.length > 0 ? `${size(left)} to go`
    : waiting > 0 ? `${waiting} waiting` : jobs.length > 0 ? 'All done' : null;
  const detail = moving.length === 0 ? (waiting > 0 ? 'Nothing is moving right now' : 'Everything has arrived')
    : speed > 0 ? `${capital(timeLeft(left / speed))}, at ${size(speed)} a second` : 'Starting';
  return (
    <Card>
      {headline && (
        <View style={styles.summary}>
          <Label kind="number">{headline}</Label>
          {detail && <Label kind="body" color="quiet">{detail}</Label>}
        </View>
      )}
      {conditions && (
        <>
          {headline && <Line />}
          <View style={styles.conditions}>
            <Fact icon={({ UNMETERED: 'wifi', METERED: 'cell', LOW_DATA: 'cell', UNAVAILABLE: 'offline' } as const)[conditions.network]}
              text={networkWords[conditions.network]} />
            <View style={{ width: StyleSheet.hairlineWidth, backgroundColor: theme.line }} />
            <Fact icon="disk" text={`${size(conditions.freeBytes)} free`} />
          </View>
        </>
      )}
    </Card>
  );
}

function Fact({ icon, text }: { icon: IconName; text: string }) {
  return (
    <View style={styles.fact}>
      <Icon name={icon} color={useTheme().quiet} size={20} />
      <Label kind="smallStrong">{text}</Label>
    </View>
  );
}

function Row({ job, uploads, onOpen }: { job: UploadJob; uploads: Uploads; onOpen: () => void }) {
  const theme = useTheme();
  const { short, group, tone, main } = tell(job, uploads.now);
  const speed = uploads.speeds[job.id];
  const uploading = job.state === 'UPLOADING';
  const detail = uploading
    ? `${percent(job)}% of ${size(job.sizeBytes)}${speed ? ` · ${timeLeft((job.sizeBytes - job.bytesTransferred) / speed)}` : ''}`
    : group === 'finished' ? size(job.sizeBytes) : null;
  const words = uploading ? detail : [short, detail].filter(Boolean).join(' · ');
  return (
    <View style={styles.row}>
      <Pressable style={({ pressed }) => [styles.open, { opacity: pressed ? 0.6 : 1 }]} onPress={onOpen}
        accessibilityRole="button" accessibilityLabel={`${nameOf(job)}, ${uploading ? 'uploading, ' : ''}${words}`}>
        <Ring share={group === 'finished' || group === 'attention' ? null : fraction(job)} tone={tone}
          icon={group === 'attention' ? 'alert' : job.state === 'COMPLETED' ? 'check' : fileIcon(job.contentType)} />
        <View style={styles.words}>
          <Label kind="strong" numberOfLines={1} ellipsizeMode="middle">{nameOf(job)}</Label>
          <Label kind="small" color={group === 'attention' || group === 'waiting' ? tone : 'quiet'}>{words}</Label>
        </View>
      </Pressable>
      {main && job.errorClass !== 'SOURCE_GONE'
        ? <RoundButton icon={mainIcon[main]} label={`${mainLabel[main]} ${nameOf(job)}`} onPress={() => uploads.run(main, job.id)} />
        : <Icon name="more" color={theme.quiet} size={18} />}
    </View>
  );
}

function Empty() {
  return (
    <View style={styles.empty}>
      <Vessel share={0} tone="accent" theme={useTheme()} height={190} />
      <Label kind="heading">Send your first file</Label>
      <Label color="quiet" style={styles.centered}>However big it is. Close the app or lose the connection, and it picks up where it stopped.</Label>
    </View>
  );
}

const capital = (text: string) => text[0].toUpperCase() + text.slice(1);

const styles = StyleSheet.create({
  fill: { flex: 1 },
  content: { paddingHorizontal: space.l, gap: space.l },
  group: { gap: space.s, marginTop: space.s },
  groupTitle: { marginLeft: space.l },
  summary: { padding: space.l + space.xs, gap: space.xs },
  conditions: { flexDirection: 'row' },
  fact: { flex: 1, flexDirection: 'row', gap: space.s, alignItems: 'center', justifyContent: 'center', padding: space.m },
  row: { flexDirection: 'row', alignItems: 'center', paddingRight: space.l, gap: space.s },
  open: { flex: 1, flexDirection: 'row', alignItems: 'center', gap: space.m, paddingLeft: space.l, paddingVertical: space.m },
  words: { flex: 1, gap: 2 },
  empty: { alignItems: 'center', gap: space.m, paddingVertical: space.xxl, paddingHorizontal: space.xl },
  centered: { textAlign: 'center' },
  bottom: { position: 'absolute', left: 0, right: 0, bottom: 0, paddingTop: space.m, paddingHorizontal: space.l, borderTopWidth: StyleSheet.hairlineWidth },
});
