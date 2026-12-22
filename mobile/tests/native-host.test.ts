import {readFileSync} from 'node:fs';
import {URL} from 'node:url';
import assert from 'node:assert/strict';
import test from 'node:test';

const source = (path: string) => readFileSync(new URL(path, import.meta.url), 'utf8');

test('the shared Swift host keeps module names used by signed JavaScript bundles', () => {
  const host = source('../../Neox/App/NeoReactHost.swift');
  const entry = source('../index.tsx');
  const modules = [...host.matchAll(/case (jobs|chat|review|connector|practice) = "([^"]+)"/g)]
    .map(([, screen, name]) => [screen, name]);
  assert.deepEqual(modules, [
    ['jobs', 'main'], ['chat', 'NeoChat'], ['review', 'NeoReview'], ['connector', 'NeoConnector'],
    ['practice', 'NeoPractice'],
  ]);
  assert.match(entry, /registerRootComponent\(JobsScreen\)/);
  const registered = [...entry.matchAll(/AppRegistry\.registerComponent\('([^']+)'/g)]
    .map(([, name]) => name);
  assert.deepEqual(registered.sort(), modules.slice(1).map(([, name]) => name).sort());
});

test('Jobs never switches back to native UI when RN is unavailable', () => {
  const jobs = source('../../Neox/App/RelayJobsView.swift');
  assert.doesNotMatch(jobs, /-neo-rn-qa|"qa":|case "fallback":/);
  assert.match(jobs, /NeoReactHost\(screen: \.jobs, props: reactProps, onUnsupported: \{ reactUnsupported = true \}\)/);
  assert.match(jobs, /NeoReactUnavailableView\(\)/);
  assert.doesNotMatch(jobs, /nativeJobsList|RelayJobDetailView|NEO_RN_PILOT/);
});

test('default XcodeGen project has one RN build and no Swift-only alternate', () => {
  const project = source('../../project.yml');
  const app = source('../../Neox/App/NeoxApp.swift');
  assert.match(project, /path: mobile\/native/);
  assert.match(project, /Bundle Neo React Native/);
  assert.match(project, /NeoMobileReactUITests:/);
  assert.doesNotMatch(project + app, /NEO_RN_PILOT|#else\s+ChatGatewayView|#else\s+StatusView/);
  assert.match(app, /ReactConnectorTab\(/);
  assert.match(app, /ReactChatTab\(/);
  assert.match(app, /ReactReviewTab\(/);
  assert.match(source('../../Neox/App/ReactConnectorTab.swift'), /ReactPracticeTab\(/);
  assert.match(source('../native/NeoMobileBridge.m'), /@"practice"/);
});
