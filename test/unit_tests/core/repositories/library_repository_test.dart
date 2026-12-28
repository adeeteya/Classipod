import 'dart:io';

import 'package:classipod/core/constants/constants.dart';
import 'package:classipod/core/models/music_metadata.dart';
import 'package:classipod/core/navigation/routes.dart';
import 'package:classipod/core/providers/filtered_audio_files_provider.dart';
import 'package:classipod/core/providers/shared_preferences_with_cache_provider.dart';
import 'package:classipod/core/repositories/library/library_metadata.dart';
import 'package:classipod/core/repositories/library/library_progress.dart';
import 'package:classipod/core/repositories/library/library_provider.dart';
import 'package:classipod/core/repositories/library/library_repository.dart';
import 'package:classipod/core/repositories/library/library_source.dart';
import 'package:classipod/core/repositories/library/missing_tracks_provider.dart';
import 'package:classipod/core/services/audio_files_service.dart';
import 'package:classipod/core/services/audio_player_service.dart';
import 'package:classipod/core/utils/artist_name_utils.dart';
import 'package:classipod/features/app_startup/controllers/splash_controller.dart';
import 'package:classipod/features/music/album/providers/album_details_provider.dart';
import 'package:classipod/features/music/playlist/models/playlist_model.dart';
import 'package:classipod/features/now_playing/models/now_playing_model.dart';
import 'package:classipod/features/settings/controller/exclude_directories_controller.dart';
import 'package:classipod/features/settings/controller/settings_preferences_controller.dart';
import 'package:classipod/features/settings/models/exclude_directory_model.dart';
import 'package:classipod/hive/hive_registrar.g.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

LibrarySong record(int id, {String volume = 'primary', int modified = 1}) =>
    LibrarySong(
      uri: 'content://media/$volume/audio/media/$id',
      volume: volume,
      path: '/$volume/$id.mp3',
      size: 100,
      modified: modified,
      metadata: {'title': 'Fallback $id', 'duration': 1234},
    );

LibrarySnapshot snapshot(
  List<LibrarySong> songs, {
  List<String> volumes = const ['primary'],
}) => LibrarySnapshot(songs: songs, volumes: volumes);

class RecordingPlayback extends AudioPlayerServiceNotifier {
  final queues = <List<MusicMetadata>>[];

  @override
  Future<void> restoreSession(List<MusicMetadata> library) async {
    queues.add(library);
  }

  @override
  Future<void> setAudioSource({
    NowPlayingType nowPlayingType = NowPlayingType.songs,
    bool preload = true,
    required List<MusicMetadata> musicMetadataList,
  }) async {
    queues.add(musicMetadataList);
  }

  @override
  Future<void> setLoopMode(LoopMode loopMode) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late LibrarySnapshot discovered;
  late LibraryRepository repository;
  late List<String> reads;
  late List<LibraryProgress> progress;
  var artwork = false;
  var fail = false;
  var failArtwork = false;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('classipod-library-test');
    Hive.init(directory.path);
    Hive.registerAdapters();
    await Hive.openBox<PlaylistModel>(Constants.playlistBoxName);
    await Hive.openBox<ExcludeDirectoryModel>(
      Constants.excludedDirectoriesBoxName,
    );
    discovered = snapshot([record(1), record(2)]);
    reads = [];
    progress = [];
    artwork = false;
    fail = false;
    failArtwork = false;
    repository = LibraryRepository(
      artworkDirectory: '${directory.path}/art',
      discover: () async => discovered,
      readTags: (uri, {artworkDirectory}) async {
        reads.add(artworkDirectory == null ? uri : 'art:$uri');
        if (fail) return {'error': 'bad file'};
        String? artworkPath;
        if (artwork && artworkDirectory != null && !failArtwork) {
          final image = File('$artworkDirectory/shared');
          await image.parent.create(recursive: true);
          await image.writeAsBytes([1, 2, 3]);
          artworkPath = image.path;
        }
        return {
          'properties': {
            'TITLE': ['Track'],
            'ARTIST': ['AC/DC'],
            'ALBUM': ['Compilation'],
            'ALBUMARTIST': ['Various Artists'],
            'TRACKNUMBER': ['2/12'],
            'DISCNUMBER': ['1/2'],
          },
          'hasCover': artwork,
          'artworkPath': artworkPath,
          if (failArtwork) 'artworkError': 'disk unavailable',
          'duration': 12345,
          'bitrate': 320,
        };
      },
    );
  });

  tearDown(() async {
    await Hive.close();
    Hive.resetAdapters();
    await directory.delete(recursive: true);
  });

  test(
    'progress can be published from an initializing library provider',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final library = FutureProvider(
        (ref) =>
            repository.load(ref.read(libraryProgressProvider.notifier).report),
      );
      expect(await container.read(library.future), hasLength(2));
      expect(
        container.read(libraryProgressProvider).phase,
        LibraryPhase.complete,
      );
    },
  );

  test('missing tracks persist and clear after successful reindex', () async {
    fail = true;
    await repository.load(progress.add);
    final container = ProviderContainer(
      overrides: [localLibraryProvider.overrideWith((_) async => [])],
    );
    addTearDown(container.dispose);
    await container.read(localLibraryProvider.future);
    final missing = container.read(missingTracksProvider);
    expect(missing, hasLength(2));
    expect(missing.first.location, '/primary/1.mp3');
    expect(missing.first.song.getTrackName, 'Fallback 1');
    expect(missing.first.artworkOnly, isFalse);
    fail = false;
    repository.requestRescan();
    await repository.load(progress.add);
    container.invalidate(localLibraryProvider);
    await container.read(localLibraryProvider.future);
    expect(container.read(missingTracksProvider), isEmpty);
  });

  test(
    'missing tracks react to exclusions without discarding diagnostics',
    () async {
      fail = true;
      discovered = snapshot([record(1), record(2, volume: 'other')]);
      await repository.load(progress.add);
      final box = Hive.box<ExcludeDirectoryModel>(
        Constants.excludedDirectoriesBoxName,
      );
      final primaryKey = await box.add(
        ExcludeDirectoryModel(directoryPath: '/primary', isExcluded: false),
      );
      final otherKey = await box.add(
        ExcludeDirectoryModel(directoryPath: '/other', isExcluded: false),
      );
      final container = ProviderContainer(
        overrides: [localLibraryProvider.overrideWith((_) async => [])],
      );
      addTearDown(container.dispose);
      await container.read(localLibraryProvider.future);
      final subscription = container.listen(missingTracksProvider, (_, _) {});
      addTearDown(subscription.close);
      expect(container.read(missingTracksProvider), hasLength(2));
      final exclusions = container.read(excludedDirectoriesProvider.notifier);
      await exclusions.toggleExcludeDirectory(
        excludeDirectoryModelKey: primaryKey,
      );
      expect(
        container.read(missingTracksProvider).map((track) => track.location),
        ['/other/2.mp3'],
      );
      await exclusions.toggleExcludeDirectory(
        excludeDirectoryModelKey: otherKey,
      );
      expect(container.read(missingTracksProvider), isEmpty);
      await exclusions.toggleExcludeDirectory(
        excludeDirectoryModelKey: primaryKey,
      );
      expect(
        container.read(missingTracksProvider).map((track) => track.location),
        ['/primary/1.mp3'],
      );
    },
  );

  test('thrown tag errors do not abort other songs or startup', () async {
    final resilient = LibraryRepository(
      artworkDirectory: '${directory.path}/art',
      discover: () async => discovered,
      readTags: (uri, {artworkDirectory}) async {
        if (uri.endsWith('1.mp3')) {
          throw const FileSystemException('unreadable');
        }
        return {'properties': <String, dynamic>{}};
      },
      closeReader: () async => throw StateError('cleanup failed'),
    );
    final songs = await resilient.load(progress.add);
    expect(songs, hasLength(2));
    expect(progress.last.phase, LibraryPhase.complete);
    expect(progress.last.failures, 1);
    final saved = Hive.box<dynamic>(LibraryRepository.boxName).get('snapshot');
    expect(saved['records'][0]['readSuccess'], isFalse);
    expect(saved['records'][1]['readSuccess'], isTrue);
  });

  test('warm startup reuses tags and counts cache hits', () async {
    await repository.load(progress.add);
    expect(progress.last.showCounts, isTrue);
    progress.clear();
    reads.clear();
    final result = await repository.load(progress.add);
    expect(result, hasLength(2));
    expect(reads, isEmpty);
    expect(progress.last.songsCached, 2);
    expect(progress.every((value) => !value.showCounts), isTrue);
    expect(progress.last.phase, LibraryPhase.complete);
  });

  test(
    'changes, additions and deletions preserve remaining song identity',
    () async {
      final first = await repository.load(progress.add);
      reads.clear();
      discovered = snapshot([record(2, modified: 2), record(3)]);
      final next = await repository.load(progress.add);
      expect(reads, hasLength(2));
      expect(next.first.identity, first.last.identity);
      expect(next.first.originalSongIndex, first.last.originalSongIndex);
      expect(
        next.last.originalSongIndex,
        greaterThan(first.last.originalSongIndex),
      );
      final stored =
          Hive.box<dynamic>(LibraryRepository.boxName).get('snapshot') as Map;
      expect(stored['records'], hasLength(2));
    },
  );

  test('refresh only reads additions and removes deleted tracks', () async {
    final first = await repository.load(progress.add);
    await LibraryRepository.updateRating(first.last.copyWith(rating: 5));
    reads.clear();
    discovered = snapshot([record(2, modified: 2), record(3)]);

    repository.requestRefresh();
    final refreshed = await repository.load(progress.add);

    expect(reads, ['art:${record(3).path}']);
    expect(refreshed.map((song) => song.identity), [
      first.last.identity,
      record(3).uri,
    ]);
    expect(refreshed.first.originalSongIndex, first.last.originalSongIndex);
    expect(refreshed.first.rating, 5);
    final saved =
        Hive.box<dynamic>(LibraryRepository.boxName).get('snapshot') as Map;
    expect(saved['records'], hasLength(2));

    reads.clear();
    repository.requestRescan();
    final reindexed = await repository.load(progress.add);
    expect(reads, ['art:${record(2).path}', 'art:${record(3).path}']);
    expect(reindexed.first.rating, 5);
  });

  test(
    'refresh does not repair existing artwork or retry failed tags',
    () async {
      artwork = true;
      final first = await repository.load(progress.add);
      await File(first.first.thumbnailPath!).delete();
      reads.clear();
      repository.requestRefresh();
      await repository.load(progress.add);
      expect(reads, isEmpty);

      fail = true;
      repository.requestRescan();
      await repository.load(progress.add);
      reads.clear();
      repository.requestRefresh();
      await repository.load(progress.add);
      expect(reads, isEmpty);
    },
  );

  test(
    'refresh reuses selected locations and can initialize an empty cache',
    () async {
      var selections = 0;
      final sourceRepository = LibraryRepository(
        artworkDirectory: directory.path,
        discover: () async => discovered,
        readTags: (uri, {artworkDirectory}) async {
          reads.add(uri);
          return <String, dynamic>{};
        },
        selectSource: () => selections++,
      );
      sourceRepository.requestRefresh();
      expect(await sourceRepository.load(progress.add), hasLength(2));
      expect(reads, hasLength(2));
      expect(selections, 0);
      sourceRepository.requestRescan();
      await sourceRepository.load(progress.add);
      expect(selections, 1);
      expect(reads, hasLength(4));
    },
  );

  test(
    'disconnected volume is retained and restored without tag reads',
    () async {
      discovered = snapshot(
        [record(1), record(2, volume: 'sd')],
        volumes: ['primary', 'sd'],
      );
      await repository.load(progress.add);
      discovered = snapshot([record(1)]);
      expect(await repository.load(progress.add), hasLength(1));
      final stored =
          Hive.box<dynamic>(LibraryRepository.boxName).get('snapshot') as Map;
      expect(stored['records'], hasLength(2));
      reads.clear();
      discovered = snapshot(
        [record(1), record(2, volume: 'sd')],
        volumes: ['primary', 'sd'],
      );
      expect(await repository.load(progress.add), hasLength(2));
      expect(reads, isEmpty);
    },
  );

  test('legacy cache is deleted and ratings are not imported', () async {
    final legacyBox = await Hive.openBox<MusicMetadata>(
      Constants.legacyMetadataBoxName,
    );
    await legacyBox.add(
      MusicMetadata(
        filePath: '/primary/2.mp3',
        rating: 4,
        originalSongIndex: 8,
      ),
    );
    await legacyBox.close();
    await LibraryRepository.deleteLegacyMetadata();
    expect(await Hive.boxExists(Constants.legacyMetadataBoxName), isFalse);
    expect(Hive.isBoxOpen(Constants.legacyMetadataBoxName), isFalse);
    final songs = await repository.load(progress.add);
    expect(songs.last.rating, 0);
    expect(songs.last.originalSongIndex, 1);
    expect(songs.last.songId, record(2).uri);
    expect(reads, hasLength(2));
  });

  test('cleanup preserves the new cache, ratings and playlist order', () async {
    final songs = await repository.load(progress.add);
    final playlists = Hive.box<PlaylistModel>(Constants.playlistBoxName);
    await playlists.add(
      PlaylistModel(name: 'Favorites', songs: [songs.last, songs.first]),
    );
    await LibraryRepository.updateRating(songs.last.copyWith(rating: 5));
    final legacyBox = await Hive.openBox<MusicMetadata>(
      Constants.legacyMetadataBoxName,
    );
    await legacyBox.add(MusicMetadata(filePath: '/unused.mp3'));
    await LibraryRepository.deleteLegacyMetadata();
    await LibraryRepository.deleteLegacyMetadata();
    reads.clear();
    final refreshed = await repository.load(progress.add);
    expect(reads, isEmpty);
    expect(refreshed.last.rating, 5);
    expect(playlists.values.single.name, 'Favorites');
    expect(playlists.values.single.songs.map((song) => song.identity), [
      songs.last.identity,
      songs.first.identity,
    ]);
    expect(playlists.values.single.songs.first.rating, 5);
    expect(await Hive.boxExists(Constants.legacyMetadataBoxName), isFalse);
  });

  test('incompatible cache refresh preserves ratings and playlists', () async {
    final songs = await repository.load(progress.add);
    final playlists = Hive.box<PlaylistModel>(Constants.playlistBoxName);
    await playlists.add(
      PlaylistModel(name: 'Favorites', songs: [songs.last, songs.first]),
    );
    await LibraryRepository.updateRating(songs.last.copyWith(rating: 5));
    final box = Hive.box<dynamic>(LibraryRepository.boxName);
    final saved = Map<String, dynamic>.from(box.get('snapshot') as Map);
    await box.put('snapshot', {
      ...saved,
      'version': LibraryRepository.cacheVersion - 1,
    });
    reads.clear();
    final refreshed = await repository.load(progress.add);
    expect(reads, hasLength(2));
    expect(refreshed.last.rating, 5);
    expect(playlists.values.single.songs.map((song) => song.identity), [
      songs.last.identity,
      songs.first.identity,
    ]);
    expect(playlists.values.single.songs.first.rating, 5);
    reads.clear();
    await repository.load(progress.add);
    expect(reads, isEmpty);
  });

  test('query failure preserves last snapshot', () async {
    await repository.load(progress.add);
    final box = Hive.box<dynamic>(LibraryRepository.boxName);
    final before = box.get('snapshot');
    final broken = LibraryRepository(
      artworkDirectory: directory.path,
      discover: () async => throw StateError('permission revoked'),
      readTags: (_, {artworkDirectory}) async => {},
    );
    await expectLater(broken.load(progress.add), throwsStateError);
    expect(box.get('snapshot'), before);
  });

  test('extraction interruption does not commit a partial index', () async {
    await repository.load(progress.add);
    final box = Hive.box<dynamic>(LibraryRepository.boxName);
    final before = box.get('snapshot');
    final interrupted = LibraryRepository(
      artworkDirectory: directory.path,
      discover: () async => snapshot([record(1, modified: 3)]),
      readTags: (_, {artworkDirectory}) async =>
          throw StateError('worker exited'),
    );
    await expectLater(interrupted.load(progress.add), throwsStateError);
    expect(box.get('snapshot'), before);
  });

  test('artwork cache hits and repair use accurate per-song totals', () async {
    artwork = true;
    final songs = await repository.load(progress.add);
    expect(progress.last.artworkTotal, 2);
    expect(progress.last.artworkCached, 2);
    expect(reads, ['art:${record(1).path}', 'art:${record(2).path}']);
    final firstLoaded = progress.firstWhere((value) => value.songsLoaded == 1);
    expect(firstLoaded.artworkCached, 1);
    expect(firstLoaded.artworkTotal, isNull);
    reads.clear();
    await repository.load(progress.add);
    expect(reads, isEmpty);
    await File(songs.first.thumbnailPath!).delete();
    await repository.load(progress.add);
    expect(reads, ['art:${record(1).path}']);
    expect(progress.last.artworkCached, 2);
  });

  test(
    'failed reads retain fallback metadata and retry next startup',
    () async {
      fail = true;
      final songs = await repository.load(progress.add);
      expect(songs.first.trackName, 'Fallback 1');
      expect(progress.last.failures, 2);
      expect(progress.last.artworkCached, 0);
      reads.clear();
      await repository.load(progress.add);
      expect(reads, hasLength(2));
    },
  );

  test(
    'first-run discovery, rescans and exclusions complete with real filtering',
    () async {
      final previousPreferences = SharedPreferencesAsyncPlatform.instance;
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      addTearDown(
        () => SharedPreferencesAsyncPlatform.instance = previousPreferences,
      );
      final playback = RecordingPlayback();
      final container = ProviderContainer(
        overrides: [
          libraryRepositoryProvider.overrideWithValue(repository),
          audioPlayerServiceProvider.overrideWith(() => playback),
        ],
      );
      addTearDown(container.dispose);
      await container.read(sharedPreferencesWithCacheProvider.future);
      await container.read(audioPlayerServiceProvider.future);
      final updates = <LibraryProgress>[];
      container.listen(
        libraryProgressProvider,
        (_, value) => updates.add(value),
      );
      await container
          .read(splashControllerProvider.future)
          .timeout(const Duration(seconds: 3));
      final router = container.read(routerProvider);
      addTearDown(router.dispose);
      expect(playback.queues, hasLength(1));
      expect(playback.queues.single, hasLength(2));
      expect(router.routeInformationProvider.value.uri.path, '/menu');
      final playlists = Hive.box<PlaylistModel>(Constants.playlistBoxName);
      await playlists.add(
        PlaylistModel(name: 'Favorites', songs: playback.queues.single),
      );
      reads.clear();
      updates.clear();
      await container
          .read(settingsPreferencesControllerProvider.notifier)
          .rescanMusicFiles();
      await container
          .read(splashControllerProvider.future)
          .timeout(const Duration(seconds: 3));
      expect(reads, hasLength(2)); // Unchanged files must still be extracted.
      expect(playback.queues, hasLength(2));
      expect(playlists.values.single.name, 'Favorites');
      expect(updates.first.phase, LibraryPhase.discovering);
      expect(updates.first.songsLoaded, 0);
      expect(updates.first.artworkCached, 0);
      expect(updates.last.phase, LibraryPhase.complete);
      expect(updates.last.songsCached, 0);
      expect(updates.last.showCounts, isTrue);
      expect(router.routeInformationProvider.value.uri.path, '/menu');
      discovered = snapshot([record(2, modified: 2), record(3)]);
      reads.clear();
      await container
          .read(settingsPreferencesControllerProvider.notifier)
          .refreshLibrary();
      await container
          .read(splashControllerProvider.future)
          .timeout(const Duration(seconds: 3));
      expect(reads, ['art:${record(3).path}']);
      expect(playback.queues, hasLength(3));
      expect(playback.queues.last.map((song) => song.identity), [
        record(2).uri,
        record(3).uri,
      ]);
      expect(playlists.values.single.name, 'Favorites');
      await container
          .read(settingsPreferencesControllerProvider.notifier)
          .rescanMusicFiles(clearPlaylists: true);
      await container
          .read(splashControllerProvider.future)
          .timeout(const Duration(seconds: 3));
      expect(playlists.isEmpty, isTrue);
      expect(playback.queues, hasLength(4));

      final directories = Hive.box<ExcludeDirectoryModel>(
        Constants.excludedDirectoriesBoxName,
      );
      expect(directories.values.single.directoryPath, '/primary');
      final exclusions = container.read(excludedDirectoriesProvider.notifier);
      await exclusions.toggleExcludeDirectory(
        excludeDirectoryModelKey: directories.keys.single,
      );
      expect(await container.read(filteredAudioFilesProvider.future), isEmpty);
      await exclusions.toggleExcludeDirectory(
        excludeDirectoryModelKey: directories.keys.single,
      );
      expect(
        await container.read(filteredAudioFilesProvider.future),
        hasLength(2),
      );
    },
  );

  test('force scan rereads songs without deleting playlists', () async {
    await repository.load(progress.add);
    reads.clear();
    repository.forceNextScan = true;
    await repository.load(progress.add);
    expect(reads, hasLength(2));
    expect(repository.forceNextScan, isFalse);
  });

  test('artwork failures do not count as cached and are retried', () async {
    artwork = true;
    failArtwork = true;
    final songs = await repository.load(progress.add);
    expect(songs.first.trackName, 'Track');
    expect(progress.last.artworkTotal, 2);
    expect(progress.last.artworkCached, 0);
    expect(progress.last.failures, 2);
    reads.clear();
    failArtwork = false;
    await repository.load(progress.add);
    expect(reads.every((value) => value.startsWith('art:')), isTrue);
    expect(progress.last.artworkCached, 2);
  });

  test('concurrent consumers share one discovery and extraction run', () async {
    final results = await Future.wait([
      repository.load(progress.add),
      repository.load(progress.add),
    ]);
    expect(results.first, results.last);
    expect(reads, hasLength(2));
  });

  test('empty library completes with zero totals', () async {
    discovered = snapshot([]);
    expect(await repository.load(progress.add), isEmpty);
    expect(progress.last.songsTotal, 0);
    expect(progress.last.artworkTotal, 0);
  });

  test('artist separators and compilation album grouping', () async {
    expect(
      splitArtistNames('AC/DC & A; B, C // D ft. E x F featuring G feat H'),
      ['AC/DC', 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H'],
    );
    expect(splitArtistNames('Xavier FEAT. X Japan X Björk & Björk'), [
      'Xavier',
      'X Japan',
      'Björk',
    ]);
    expect(splitArtistNames('AC/DC/ A / B'), ['AC/DC', 'A', 'B']);
    final parsed = libraryMetadata(record(1), {
      'properties': {
        'ARTIST': ['A & B', 'B // AC/DC'],
        'ALBUMARTIST': ['C featuring D'],
        'GENRE': ['R&B', 'Rock; Pop'],
      },
    }, index: 0);
    expect(parsed.trackArtistNames, ['A', 'B', 'AC/DC']);
    expect(parsed.albumArtistNames, ['C', 'D']);
    expect(parsed.genres, ['R&B', 'Rock', 'Pop']);
    final fallback = libraryMetadata(
      const LibrarySong(
        uri: 'file:///song',
        volume: 'disk',
        size: 1,
        modified: 1,
        metadata: {'artist': 'A & B', 'album_artist': 'C ft. D'},
      ),
      {},
      index: 0,
    );
    expect(fallback.trackArtistNames, ['A', 'B']);
    expect(fallback.albumArtistNames, ['C', 'D']);
    expect(conservativeNames(['AC/DC', 'Earth, Wind & Fire', 'A; B']), [
      'AC/DC',
      'Earth, Wind & Fire',
      'A',
      'B',
    ]);
    final songs = await repository.load(progress.add);
    expect(songs.first.albumArtistName, 'Various Artists');
    expect(songs.first.albumLength, 12);
    expect(buildAlbumDetails(songs), hasLength(1));
    expect(
      buildAlbumDetails([
        songs.first,
        songs.last.copyWith(albumArtistNames: ['Another artist']),
      ]),
      hasLength(2),
    );
  });

  test('guest artists do not split an album without album artist', () {
    MusicMetadata track(int number, Map<String, List<String>> tags) =>
        libraryMetadata(
          LibrarySong(
            uri: 'file:///$number',
            volume: 'disk',
            size: 1,
            modified: 1,
          ),
          {
            'properties': {
              'ALBUM': ['Random Access Memories'],
              'TRACKNUMBER': ['$number'],
              ...tags,
            },
          },
          index: number,
        );
    final songs = [
      track(8, {
        'ARTIST': [
          'Daft Punk, Pharrell Williams, Nile Rodgers',
          'Daft Punk',
          'Pharrell Williams',
          'Nile Rodgers',
        ],
      }),
      track(1, {
        'ARTIST': ['Daft Punk'],
      }),
      track(5, {
        'ARTIST': ['Daft Punk', 'Julian Casablancas'],
        'ALBUMARTIST': ['Daft Punk'],
      }),
      track(6, {
        'ARTIST': ['Daft Punk/ Pharrell Williams'],
      }),
    ];
    final album = buildAlbumDetails(songs).single;
    expect(album.albumArtistName, 'Daft Punk');
    expect(album.albumSongs.map((song) => song.trackNumber), [1, 5, 6, 8]);
    expect(songs.every((song) => song.getAlbumDetail == album), isTrue);
    expect(songs.last.trackArtistNames, ['Daft Punk', 'Pharrell Williams']);
    expect(
      buildAlbumDetails([
        songs.first,
        track(1, {
          'ARTIST': ['Another artist'],
        }),
      ]),
      hasLength(2),
    );
  });
}
