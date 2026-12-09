import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:classipod/core/constants/constants.dart';
import 'package:classipod/core/utils/artist_name_utils.dart';
import 'package:classipod/features/music/album/models/album_model.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart';

String? normalizeMetadataString(String? value) {
  if (value == null || value.isEmpty) {
    return value;
  }

  final codeUnits = value.codeUnits;

  if (codeUnits.isEmpty || codeUnits.first != 0xFFFE) {
    return value;
  }

  final StringBuffer buffer = StringBuffer();

  for (final int unit in codeUnits) {
    final int swappedUnit = ((unit & 0xFF) << 8) | (unit >> 8);

    if (swappedUnit == 0xFEFF) {
      continue;
    }

    buffer.writeCharCode(swappedUnit);
  }

  final String normalizedValue = buffer.toString();

  return normalizedValue.isEmpty ? value : normalizedValue;
}

List<String>? _splitNullableArtistNames(String? artist) {
  return artist == null ? null : splitArtistNames(artist);
}

/// Server songs saved before the Hive adapter stored the server fields
/// still carry them in their ID: `subsonic:<serverId>:<encoded song id>`.
(String, String)? _subsonicIds(String? songId) {
  final parts = songId?.split(':');
  if (parts == null || parts.length != 3 || parts[0] != 'subsonic') {
    return null;
  }
  return (parts[1], Uri.decodeComponent(parts[2]));
}

class MusicMetadata extends HiveObject {
  final String? serverId;
  final String? remoteSongId;
  final String? remoteAlbumId;
  final String? remoteArtworkId;

  bool get isSubsonic => serverId != null && remoteSongId != null;

  final String? songId;
  final String? sourceVolume;
  final String? contentUri;
  final List<String>? albumArtistNames;

  String get identity => songId ?? filePath ?? '$originalSongIndex';

  /// Name of the track.
  final String? trackName;

  /// Names of the artists performing in the track.
  final List<String>? trackArtistNames;

  /// Name of the album.
  final String? albumName;

  /// Name of the album artist.
  final String? albumArtistName;

  /// Position of track in the album.
  final int? trackNumber;

  /// Number of tracks in the album.
  final int? albumLength;

  /// Year of the track.
  final int? year;

  /// Genres of the track.
  final List<String> genres;

  /// Number of the disc.
  final int? discNumber;

  /// Mime type.
  final String? mimeType;

  /// Duration of the track in milliseconds.
  final int? trackDuration;

  /// Bitrate of the track.
  final int? bitrate;

  /// File path of the audio file.
  final String? filePath;

  /// File path of the thumbnail album art file.
  final String? thumbnailPath;

  /// Original Song Index
  final int originalSongIndex;

  /// Bool to Indicate that the File is Located On-Device
  final bool isOnDevice;

  /// Rating of the track.
  final int rating;

  final String? lyrics;

  MusicMetadata({
    String? serverId,
    String? remoteSongId,
    this.remoteAlbumId,
    this.remoteArtworkId,
    this.songId,
    this.sourceVolume,
    this.contentUri,
    this.albumArtistNames,
    this.trackName,
    this.trackArtistNames,
    this.albumName,
    this.albumArtistName,
    this.trackNumber,
    this.albumLength,
    this.year,
    this.genres = const [],
    this.discNumber,
    this.mimeType,
    this.trackDuration,
    this.bitrate,
    this.filePath,
    this.thumbnailPath,
    this.originalSongIndex = 0,
    this.isOnDevice = true,
    this.rating = 0,
    this.lyrics,
  }) : serverId = serverId ?? _subsonicIds(songId)?.$1,
       remoteSongId = remoteSongId ?? _subsonicIds(songId)?.$2;

  factory MusicMetadata.fromMap(Map<String, dynamic> map) => MusicMetadata(
    serverId: map['serverId'],
    remoteSongId: map['remoteSongId'],
    remoteAlbumId: map['remoteAlbumId'],
    remoteArtworkId: map['remoteArtworkId'],
    songId: map['songId'],
    trackName: normalizeMetadataString(map['metadata']['trackName']),
    trackArtistNames: _splitNullableArtistNames(
      normalizeMetadataString(map['metadata']['trackArtistNames']),
    ),
    albumName: normalizeMetadataString(map['metadata']['albumName']),
    albumArtistName: normalizeMetadataString(
      map['metadata']['albumArtistName'],
    ),
    trackNumber: parseInteger(map['metadata']['trackNumber']),
    albumLength: parseInteger(map['metadata']['albumLength']),
    year: parseInteger(map['metadata']['year']),
    genres: map['genres'],
    discNumber: parseInteger(map['metadata']['discNumber']),
    mimeType: map['metadata']['mimeType'],
    trackDuration: parseInteger(map['metadata']['trackDuration']),
    bitrate: parseInteger(map['metadata']['bitrate']),
    filePath: map['filePath'],
    thumbnailPath: map['thumbnailPath'],
    originalSongIndex: map['originalSongIndex'],
    isOnDevice: map['isOnDevice'],
    rating: map['rating'],
    lyrics: map['lyrics'],
  );

  Map<String, dynamic> toMap() => {
    'serverId': serverId,
    'remoteSongId': remoteSongId,
    'remoteAlbumId': remoteAlbumId,
    'remoteArtworkId': remoteArtworkId,
    'songId': songId,
    'trackName': trackName,
    'trackArtistNames': trackArtistNames,
    'albumName': albumName,
    'albumArtistName': albumArtistName,
    'trackNumber': trackNumber,
    'albumLength': albumLength,
    'year': year,
    'genres': genres,
    'discNumber': discNumber,
    'mimeType': mimeType,
    'trackDuration': trackDuration,
    'bitrate': bitrate,
    'filePath': filePath,
    'thumbnailPath': thumbnailPath,
    'originalSongIndex': originalSongIndex,
    'isOnDevice': isOnDevice,
    'rating': rating,
    'lyrics': lyrics,
  };

  factory MusicMetadata.fromJson(String source) =>
      MusicMetadata.fromMap(jsonDecode(source));

  String toJson() => jsonEncode(toMap());

  MusicMetadata copyWith({
    String? serverId,
    String? remoteSongId,
    String? remoteAlbumId,
    String? remoteArtworkId,
    String? songId,
    String? sourceVolume,
    String? contentUri,
    List<String>? albumArtistNames,
    String? trackName,
    List<String>? trackArtistNames,
    String? albumName,
    String? albumArtistName,
    int? trackNumber,
    int? albumLength,
    int? year,
    List<String>? genres,
    int? discNumber,
    String? mimeType,
    int? trackDuration,
    int? bitrate,
    String? filePath,
    String? thumbnailPath,
    int? originalSongIndex,
    bool? isOnDevice,
    int? rating,
    String? lyrics,
  }) {
    return MusicMetadata(
      serverId: serverId ?? this.serverId,
      remoteSongId: remoteSongId ?? this.remoteSongId,
      remoteAlbumId: remoteAlbumId ?? this.remoteAlbumId,
      remoteArtworkId: remoteArtworkId ?? this.remoteArtworkId,
      songId: songId ?? this.songId,
      sourceVolume: sourceVolume ?? this.sourceVolume,
      contentUri: contentUri ?? this.contentUri,
      albumArtistNames: albumArtistNames ?? this.albumArtistNames,
      trackName: trackName ?? this.trackName,
      trackArtistNames: trackArtistNames ?? this.trackArtistNames,
      albumName: albumName ?? this.albumName,
      albumArtistName: albumArtistName ?? this.albumArtistName,
      trackNumber: trackNumber ?? this.trackNumber,
      albumLength: albumLength ?? this.albumLength,
      year: year ?? this.year,
      genres: genres ?? this.genres,
      discNumber: discNumber ?? this.discNumber,
      mimeType: mimeType ?? this.mimeType,
      trackDuration: trackDuration ?? this.trackDuration,
      bitrate: bitrate ?? this.bitrate,
      filePath: filePath ?? this.filePath,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      originalSongIndex: originalSongIndex ?? this.originalSongIndex,
      isOnDevice: isOnDevice ?? this.isOnDevice,
      rating: rating ?? this.rating,
      lyrics: lyrics ?? this.lyrics,
    );
  }

  AudioSource toAudioSource() {
    if (isSubsonic) {
      throw StateError('Subsonic tracks require a playback resolver');
    }
    if (isOnDevice) {
      return AudioSource.uri(
        contentUri != null ? Uri.parse(contentUri!) : Uri.file(filePath ?? ''),
        tag: MediaItem(
          id: identity,
          title: trackName ?? "Unknown Song",
          album: albumName ?? "Unknown Album",
          artist: getTrackArtistNames,
          genre: genres.isEmpty ? null : genres[0],
          duration: trackDuration != null
              ? Duration(milliseconds: trackDuration!)
              : null,
          artUri: thumbnailPath == null ? null : Uri.file(thumbnailPath!),
          rating: Rating.newStarRating(RatingStyle.range5stars, rating),
          extras: {"loadThumbnailUri": true},
        ),
      );
    } else {
      return AudioSource.uri(
        Uri.parse(filePath ?? ''),
        tag: MediaItem(
          id: identity,
          title: trackName ?? "Unknown Song",
          album: albumName ?? "Unknown Album",
          artist: getTrackArtistNames,
          genre: genres.isEmpty ? null : genres[0],
          duration: trackDuration != null
              ? Duration(milliseconds: trackDuration!)
              : null,
          artUri: thumbnailPath == null
              ? Uri.parse(Constants.defaultNotificationAlbumArtImageUrl)
              : Uri.file(thumbnailPath!),
          rating: Rating.newStarRating(RatingStyle.range5stars, rating),
        ),
      );
    }
  }

  @override
  String toString() => toJson().toString();

  String get getTrackName {
    return trackName ?? 'Unknown Song';
  }

  String get getAlbumName {
    return albumName ?? "Unknown Album";
  }

  String get getAlbumArtistName {
    return albumArtistName ?? "Unknown Album Artist";
  }

  String get getPrimaryAlbumArtistName {
    final artistNames = splitArtistNames(getAlbumArtistName);
    return artistNames.isEmpty ? "Unknown Album Artist" : artistNames.first;
  }

  int get getTrackNumber {
    return trackNumber ?? 0;
  }

  int get getTrackDuration {
    return trackDuration ?? 0;
  }

  String get getMainArtistName {
    return trackArtistNames?.firstOrNull ?? "Unknown Artist";
  }

  String? get getTrackArtistNames {
    return trackArtistNames?.toString().substring(
      1,
      trackArtistNames.toString().length - 1,
    );
  }

  String get getMainGenre {
    return genres.isNotEmpty ? genres[0] : "Unknown Genre";
  }

  AlbumModel get getAlbumDetail {
    return AlbumModel(
      albumName: getAlbumName,
      albumArtPath: thumbnailPath,
      albumArtistName: getAlbumArtistName,
      albumSongs: [this],
    );
  }

  String? get parentDirectoryPath {
    if (!isOnDevice || filePath == null) return null;

    // Normalize separators to forward slash for processing
    String normalizedPath = filePath!.replaceAll('\\', '/');

    // Remove trailing slash if present
    if (normalizedPath.endsWith('/')) {
      normalizedPath = normalizedPath.substring(0, normalizedPath.length - 1);
    }

    // Find the last separator index
    final int lastSeparatorIndex = normalizedPath.lastIndexOf('/');

    // If no separator found, return root (or empty string)
    if (lastSeparatorIndex == -1) return null;

    String parent = normalizedPath.substring(0, lastSeparatorIndex);

    // For Windows: if the path is like C:/folder, preserve the drive letter and slash
    if (parent.length == 2 && parent[1] == ':') {
      parent += '/';
    }

    // Restore original backslashes on Windows if needed
    if (filePath!.contains('\\')) {
      parent = parent.replaceAll('/', '\\');
    }

    return parent;
  }

  @override
  bool operator ==(Object other) {
    return other is MusicMetadata &&
        serverId == other.serverId &&
        remoteSongId == other.remoteSongId &&
        trackName == other.trackName &&
        listEquals(trackArtistNames, other.trackArtistNames) &&
        albumName == other.albumName &&
        albumArtistName == other.albumArtistName &&
        trackNumber == other.trackNumber &&
        albumLength == other.albumLength &&
        year == other.year &&
        listEquals(genres, other.genres) &&
        discNumber == other.discNumber &&
        mimeType == other.mimeType &&
        trackDuration == other.trackDuration &&
        bitrate == other.bitrate &&
        filePath == other.filePath &&
        rating == other.rating &&
        lyrics == other.lyrics;
  }

  @override
  int get hashCode => Object.hash(
    serverId,
    remoteSongId,
    trackName,
    trackArtistNames,
    albumName,
    albumArtistName,
    trackNumber,
    albumLength,
    year,
    genres,
    discNumber,
    mimeType,
    trackDuration,
    bitrate,
    filePath,
    rating,
    lyrics,
  );
}

int? parseInteger(dynamic value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return value;
  } else if (value is String) {
    try {
      try {
        return int.parse(value);
      } catch (_) {
        return int.parse(value.split('/').first);
      }
    } catch (_) {}
  }
  return null;
}
