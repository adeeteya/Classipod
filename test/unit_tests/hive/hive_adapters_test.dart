import 'dart:io';

import 'package:classipod/core/models/music_metadata.dart';
import 'package:classipod/hive/hive_registrar.g.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  test('server songs keep their server fields through a reopen', () async {
    final directory = await Directory.systemTemp.createTemp('hive-adapters-');
    addTearDown(() => directory.delete(recursive: true));
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(2)) Hive.registerAdapters();
    var box = await Hive.openBox<dynamic>('songs');
    await box.put(
      'song',
      MusicMetadata(
        serverId: 'server',
        remoteSongId: 'song',
        remoteAlbumId: 'album',
        remoteArtworkId: 'art',
        songId: 'subsonic:server:song',
        isOnDevice: false,
      ),
    );
    // Closing drops the in-memory copy, so the read below decodes disk.
    await box.close();
    box = await Hive.openBox<dynamic>('songs');
    final song = box.get('song') as MusicMetadata;
    await Hive.close();
    expect(song.isSubsonic, isTrue);
    expect(song.serverId, 'server');
    expect(song.remoteSongId, 'song');
    expect(song.remoteAlbumId, 'album');
    expect(song.remoteArtworkId, 'art');
  });

  test('songs saved without server fields get them back from the ID', () {
    final song = MusicMetadata(
      songId: 'subsonic:server:a%3Ab',
      isOnDevice: false,
    );
    expect(song.serverId, 'server');
    expect(song.remoteSongId, 'a:b');
    expect(song.isSubsonic, isTrue);
    expect(MusicMetadata(songId: 'content-1').isSubsonic, isFalse);
  });
}
