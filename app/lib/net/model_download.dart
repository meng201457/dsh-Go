// Downloads a model's files into the app's cache: resumable
// (`<file>.dsh-go.part` + an HTTP range), checked against the pinned size and
// SHA-256 before the file takes its final name, and stopped by a stall rather
// than by a total deadline (a 240 MB file on a slow line is fine; a dead one
// is not). Runs in its own isolate: hashing 240 MB must not touch the UI.
//
// 瘦身包不带声音：朗读/语音通话/本机语音模型已删除；伙伴的本地记忆模型仍要下载
// 权重，所以这个通用下载器留在这里（不再是语音模型专用）。

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

/// Why a download stopped.
enum ModelDownloadError { network, timeout, certificate, http, integrity, storage, cancelled, unknown }

class ModelDownloadException implements Exception {
  const ModelDownloadException(this.kind, {this.status, this.file});

  final ModelDownloadError kind;

  /// HTTP status, for [ModelDownloadError.http].
  final int? status;

  /// The file it stopped at.
  final String? file;

  @override
  String toString() =>
      'ModelDownloadException(${kind.name}${status == null ? '' : ' $status'}${file == null ? '' : ' $file'})';
}

/// One file: where it goes, what it must be, where to get it (tried in order).
class ModelDownloadJob {
  const ModelDownloadJob({required this.urls, required this.path, required this.bytes, required this.sha256});

  final List<Uri> urls;
  final String path;
  final int bytes;
  final String sha256;

  String get partPath => '$path.dsh-go.part';

  List<Object> toWire() => [path, bytes, sha256, ...urls.map((u) => u.toString())];

  static ModelDownloadJob fromWire(List<Object?> w) => ModelDownloadJob(
    path: w[0]! as String,
    bytes: w[1]! as int,
    sha256: w[2]! as String,
    urls: [for (final u in w.skip(3)) Uri.parse(u! as String)],
  );
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Downloads [jobs] in order. [onProgress] gets the bytes in place across all
/// jobs (complete files plus partial ones), at most every [progressEvery].
/// Throws [ModelDownloadException]; partial files stay for the next run
/// unless their content proved wrong.
Future<void> downloadModelFiles(
  List<ModelDownloadJob> jobs, {
  required void Function(int done) onProgress,
  bool Function()? cancelled,
  HttpClient Function()? clientFactory,
  Duration stall = const Duration(seconds: 30),
  Duration progressEvery = const Duration(milliseconds: 250),
}) async {
  final client = (clientFactory ?? HttpClient.new)()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 5)
    ..userAgent = 'dsh-go';
  bool stop() => cancelled?.call() ?? false;
  var finished = 0;
  var last = DateTime.fromMillisecondsSinceEpoch(0);
  void report(int current, {bool force = false}) {
    final now = DateTime.now();
    if (!force && now.difference(last) < progressEvery) return;
    last = now;
    onProgress(finished + current);
  }

  try {
    for (final job in jobs) {
      if (stop()) throw const ModelDownloadException(ModelDownloadError.cancelled);
      final target = File(job.path);
      if (target.existsSync() && target.lengthSync() == job.bytes) {
        finished += job.bytes;
        report(0, force: true);
        continue;
      }
      ModelDownloadException? failure;
      for (final url in job.urls) {
        try {
          await _fetch(client, job, url, stall: stall, stop: stop, report: report);
          failure = null;
          break;
        } on ModelDownloadException catch (e) {
          // A cancel can surface as a broken connection (the client is closed under it).
          if (stop()) throw ModelDownloadException(ModelDownloadError.cancelled, file: e.file);
          if (e.kind == ModelDownloadError.cancelled || e.kind == ModelDownloadError.storage) rethrow;
          failure = e;
        }
      }
      if (job.urls.isEmpty) failure = ModelDownloadException(ModelDownloadError.unknown, file: _name(job.path));
      if (failure != null) throw failure;
      finished += job.bytes;
      report(0, force: true);
    }
  } finally {
    client.close(force: true);
  }
}

String _name(String path) => path.substring(path.lastIndexOf('/') + 1);

Future<void> _fetch(
  HttpClient client,
  ModelDownloadJob job,
  Uri url, {
  required Duration stall,
  required bool Function() stop,
  required void Function(int current, {bool force}) report,
}) async {
  final name = _name(job.path);
  final part = File(job.partPath);
  IOSink? sink;
  try {
    await part.parent.create(recursive: true);
    var offset = part.existsSync() ? part.lengthSync() : 0;
    if (offset > job.bytes) {
      await part.delete();
      offset = 0;
    }
    final digestOut = _DigestSink();
    var hasher = sha256.startChunkedConversion(digestOut);
    if (offset > 0) {
      await for (final chunk in part.openRead()) {
        hasher.add(chunk);
      }
    }
    if (offset < job.bytes) {
      final request = await client.getUrl(url).timeout(stall);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (offset > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      final response = await request.close().timeout(stall);
      if (response.statusCode == HttpStatus.ok) {
        // No range support (or a fresh start): from the first byte.
        offset = 0;
        hasher = sha256.startChunkedConversion(digestOut);
        sink = part.openWrite();
      } else if (response.statusCode == HttpStatus.partialContent && _rangeStart(response) == offset) {
        sink = part.openWrite(mode: FileMode.append);
      } else {
        // Not read: an error body can be held open without a byte forever
        // (no stall applies to it). Cancelling closes the connection.
        await response.listen(null).cancel().catchError((_) {});
        throw ModelDownloadException(ModelDownloadError.http, status: response.statusCode, file: name);
      }
      var received = offset;
      report(received, force: true);
      // Await the file consumer so an asynchronous write failure reaches this catch.
      await sink.addStream(
        response.timeout(stall).map((chunk) {
          if (stop()) throw ModelDownloadException(ModelDownloadError.cancelled, file: name);
          received += chunk.length;
          if (received > job.bytes) throw ModelDownloadException(ModelDownloadError.integrity, file: name);
          hasher.add(chunk);
          report(received);
          return chunk;
        }),
      );
      await sink.close();
      sink = null;
    }
    // A cancel that came with the last chunk still wins; the whole .part is reused next time.
    if (stop()) throw ModelDownloadException(ModelDownloadError.cancelled, file: name);
    hasher.close();
    if (part.lengthSync() != job.bytes || digestOut.value.toString() != job.sha256) {
      await part.delete().catchError((_) => part);
      throw ModelDownloadException(ModelDownloadError.integrity, file: name);
    }
    await part.rename(job.path);
  } on ModelDownloadException {
    rethrow;
  } on TimeoutException {
    throw ModelDownloadException(ModelDownloadError.timeout, file: name);
  } on HandshakeException {
    throw ModelDownloadException(ModelDownloadError.certificate, file: name);
  } on TlsException {
    throw ModelDownloadException(ModelDownloadError.certificate, file: name);
  } on FileSystemException catch (e) {
    // ENOSPC (28) and EDQUOT (122): out of room.
    final code = e.osError?.errorCode;
    throw ModelDownloadException(
      code == 28 || code == 122 ? ModelDownloadError.storage : ModelDownloadError.unknown,
      file: name,
    );
  } on SocketException {
    throw ModelDownloadException(ModelDownloadError.network, file: name);
  } on HttpException {
    throw ModelDownloadException(ModelDownloadError.network, file: name);
  } catch (_) {
    throw ModelDownloadException(ModelDownloadError.unknown, file: name);
  } finally {
    await sink?.close().catchError((_) {});
  }
}

int? _rangeStart(HttpClientResponse response) {
  final range = response.headers.value(HttpHeaders.contentRangeHeader);
  final match = RegExp(r'^bytes (\d+)-').firstMatch(range ?? '');
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// [downloadModelFiles] in a background isolate.
class ModelDownloadTask {
  ModelDownloadTask._(this._control, this.progress, this.done);

  SendPort? _control;

  /// Bytes in place so far (same as [downloadModelFiles]'s `onProgress`).
  final Stream<int> progress;

  /// Completes when every file is in place; errors with [ModelDownloadException].
  final Future<void> done;

  /// Stops at the next chunk; [done] then errors with `cancelled`.
  void cancel() => _control?.send('cancel');

  static Future<ModelDownloadTask> start(List<ModelDownloadJob> jobs) async {
    final port = ReceivePort();
    final progress = StreamController<int>.broadcast();
    final done = Completer<void>();
    final control = Completer<SendPort>();
    port.listen((message) {
      if (message is SendPort) {
        control.complete(message);
      } else if (message is int) {
        progress.add(message);
      } else if (message is List && message.isNotEmpty) {
        if (message[0] == 'ok') {
          if (!done.isCompleted) done.complete();
        } else if (!done.isCompleted) {
          final kind = ModelDownloadError.values.firstWhere(
            (k) => k.name == message[1],
            orElse: () => ModelDownloadError.unknown,
          );
          done.completeError(ModelDownloadException(kind, status: message[2] as int?, file: message[3] as String?));
        }
        port.close();
        unawaited(progress.close());
      }
    });
    try {
      await Isolate.spawn(_main, [port.sendPort, for (final j in jobs) j.toWire()], debugName: 'model-download');
    } catch (_) {
      port.close();
      unawaited(progress.close());
      rethrow;
    }
    final task = ModelDownloadTask._(null, progress.stream, done.future);
    task._control = await control.future;
    return task;
  }

  static Future<void> _main(List<Object?> args) async {
    final out = args[0]! as SendPort;
    final jobs = [for (final w in args.skip(1)) ModelDownloadJob.fromWire(w! as List<Object?>)];
    final control = ReceivePort();
    var cancelled = false;
    HttpClient? client;
    control.listen((m) {
      if (m != 'cancel') return;
      cancelled = true;
      // Ends a stalled read now instead of at the stall timeout.
      client?.close(force: true);
    });
    out.send(control.sendPort);
    try {
      await downloadModelFiles(
        jobs,
        onProgress: out.send,
        cancelled: () => cancelled,
        clientFactory: () => client = HttpClient(),
      );
      out.send(const ['ok']);
    } on ModelDownloadException catch (e) {
      out.send(['error', e.kind.name, e.status, e.file]);
    } catch (_) {
      out.send(['error', ModelDownloadError.unknown.name, null, null]);
    } finally {
      control.close();
    }
  }
}
