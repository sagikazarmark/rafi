{ buildWorker, buildWorkerBundle }:

buildWorkerBundle {
  worker = buildWorker ./. { };
}
