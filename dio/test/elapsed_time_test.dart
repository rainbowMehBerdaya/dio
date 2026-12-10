@TestOn('vm')
library elapsed_time_test;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:test/test.dart';

const _delay = Duration(milliseconds: 300);

void main() {
  late HttpServer server;
  late Dio dio;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      if (request.uri.path == '/slow') {
        await Future<void>.delayed(_delay);
      }
      request.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'echo': body}));
      await request.response.close();
    });
    dio = Dio(BaseOptions(baseUrl: 'http://localhost:${server.port}'));
  });

  tearDown(() async {
    dio.close(force: true);
    await server.close(force: true);
  });

  const keys = ['connectionDuration', 'sentDuration', 'receiveDuration'];

  for (final type in [
    ResponseType.json,
    ResponseType.plain,
    ResponseType.bytes,
  ]) {
    test('all phases are present for a GET with $type', () async {
      final response = await dio.get<dynamic>(
        '/fast',
        options: Options(responseType: type),
      );
      expect(response.elapsedTime.keys, unorderedEquals(keys));
      for (final d in response.elapsedTime.values) {
        expect(d, lessThan(const Duration(seconds: 2)));
      }
    });
  }

  test('a delayed response is only reflected in receiveDuration', () async {
    final response = await dio.get<dynamic>('/slow');
    final t = response.elapsedTime;
    expect(t['receiveDuration']!, greaterThanOrEqualTo(_delay));
    expect(t['connectionDuration']!, lessThan(_delay));
    expect(t['sentDuration']!, lessThan(_delay));
  });

  test('sentDuration is small for a request without a body', () async {
    final response = await dio.get<dynamic>('/fast');
    expect(
      response.elapsedTime['sentDuration']!,
      lessThan(const Duration(milliseconds: 100)),
    );
  });

  test('sentDuration records the time spent writing the body only', () async {
    const sendDelay = Duration(milliseconds: 300);
    Stream<Uint8List> body() async* {
      yield Uint8List.fromList(utf8.encode('abc'));
      await Future<void>.delayed(sendDelay);
      yield Uint8List.fromList(utf8.encode('def'));
    }

    final response = await dio.post<dynamic>(
      '/fast',
      data: body(),
      options: Options(headers: {Headers.contentLengthHeader: 6}),
    );
    expect(response.data, {'echo': 'abcdef'});
    final t = response.elapsedTime;
    expect(t['sentDuration']!, greaterThanOrEqualTo(sendDelay));
    // The phases are not cumulative: the send delay is not part of the
    // other phases.
    expect(t['connectionDuration']!, lessThan(sendDelay));
    expect(t['receiveDuration']!, lessThan(sendDelay));
  });

  test('receiveDuration excludes response transformation', () async {
    dio.transformer = _SlowTransformer(const Duration(milliseconds: 400));
    final response = await dio.get<dynamic>('/fast');
    expect(
      response.elapsedTime['receiveDuration']!,
      lessThan(const Duration(milliseconds: 300)),
    );
  });

  test('receiveDuration is recorded for a stream response once done', () async {
    final response = await dio.get<ResponseBody>(
      '/slow',
      options: Options(responseType: ResponseType.stream),
    );
    expect(response.elapsedTime.keys, contains('sentDuration'));
    await response.data!.stream.drain<void>();
    expect(
      response.elapsedTime['receiveDuration']!,
      greaterThanOrEqualTo(_delay),
    );
  });

  test('an adapter without timings yields a mutable empty map', () async {
    dio.httpClientAdapter = _FakeAdapter();
    final response = await dio.get<dynamic>('/');
    expect(response.elapsedTime, isEmpty);
    response.elapsedTime['x'] = Duration.zero;
    expect(response.elapsedTime, hasLength(1));
  });
}

class _SlowTransformer extends BackgroundTransformer {
  _SlowTransformer(this.delay);

  final Duration delay;

  @override
  Future<dynamic> transformResponse(
    RequestOptions options,
    ResponseBody responseBody,
  ) async {
    final result = await super.transformResponse(options, responseBody);
    await Future<void>.delayed(delay);
    return result;
  }
}

class _FakeAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      ResponseBody.fromString('{}', 200);

  @override
  void close({bool force = false}) {}
}
