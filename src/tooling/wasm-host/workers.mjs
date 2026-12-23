// Re-exec the same guest with fresh memory, globals and file handles.
// The test runner queues up to --jobs children, then waits for any one.
// Only compiled code is shared. Each worker publishes its wait status
// before waking the parent, which can be blocked inside a Wasm import.
import fs from 'node:fs';
import { Worker, workerData, isMainThread } from 'node:worker_threads';

if (!isMainThread && workerData?.coilChild) {
  const { status, changed } = workerData;
  process.once('exit', code => {
    Atomics.store(status, 0, (code & 255) << 8);
    Atomics.add(changed, 0, 1);
    Atomics.notify(changed, 0);
  });
  // The parent can be in waitpid, unable to service a JS error event.
  process.on('uncaughtException', error => {
    fs.writeSync(2, (error.stack || String(error)) + '\n');
    process.exit(1);
  });
}

export function children() {
  const jobs = new Map();
  const changed = new Int32Array(new SharedArrayBuffer(4));
  function spawn(data) {
    const status = new Int32Array(new SharedArrayBuffer(4));
    status[0] = -1;
    const worker = new Worker(new URL('./run-standalone.mjs', import.meta.url), {
      workerData: { ...data, coilChild: true, status, changed },
      env: {},
    });
    const id = worker.threadId;
    jobs.set(id, { worker, status });
    return id;
  }
  function wait(pid, nonblocking) {
    for (;;) {
      const epoch = Atomics.load(changed, 0);
      let found = false;
      for (const [id, job] of jobs) {
        if (pid !== -1 && id !== pid) continue;
        found = true;
        const status = Atomics.load(job.status, 0);
        if (status < 0) continue;
        jobs.delete(id);
        return { id, status };
      }
      if (!found) return null;
      if (nonblocking) return { id: 0 };
      Atomics.wait(changed, 0, epoch);
    }
  }
  // Call THEN once every child has ended, those nobody waited for too.
  function ended(then) {
    const running = [...jobs.values()].filter(job => Atomics.load(job.status, 0) < 0);
    let left = running.length;
    if (!left) then();
    for (const { worker } of running) worker.once('exit', () => { if (!--left) then(); });
  }
  return { spawn, wait, ended };
}
