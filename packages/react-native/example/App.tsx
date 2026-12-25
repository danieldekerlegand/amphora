import React, { useEffect, useState } from 'react';
import { SafeAreaView, Text } from 'react-native';
import { addListener, getJobs, restoreUploads, type UploadJob } from '@amphora/react-native';
import { runE2e, type E2eProps } from './src/e2e';

export default function App({ source, endpoint }: Partial<E2eProps>) {
  const [jobs, setJobs] = useState<UploadJob[]>([]);

  useEffect(() => {
    restoreUploads().then((restored) => setJobs(restored.jobs));
    return addListener(() => getJobs().then(setJobs));
  }, []);

  useEffect(() => {
    if (source && endpoint) runE2e({ source, endpoint });
  }, [source, endpoint]);

  return (
    <SafeAreaView>
      {jobs.map((job) => (
        <Text key={job.id}>{`${job.sourceUri} ${job.state}`}</Text>
      ))}
    </SafeAreaView>
  );
}
