import 'dart:async';
import 'dart:io' as io;

import 'package:classipod/core/constants/constants.dart';
import 'package:classipod/core/navigation/routes.dart';
import 'package:classipod/core/providers/filtered_audio_files_provider.dart';
import 'package:classipod/core/repositories/library/library_progress.dart';
import 'package:classipod/core/repositories/library/library_provider.dart';
import 'package:classipod/core/services/audio_files_service.dart';
import 'package:classipod/core/services/audio_player_service.dart';
import 'package:classipod/core/subsonic/subsonic_controller.dart';
import 'package:classipod/features/app_startup/controllers/splash_controller.dart';
import 'package:classipod/features/music/playlist/models/playlist_model.dart';
import 'package:classipod/features/settings/controller/desktop_fullscreen_stub.dart'
    if (dart.library.io) 'package:classipod/features/settings/controller/desktop_fullscreen_io.dart';
import 'package:classipod/features/settings/models/app_theme.dart';
import 'package:classipod/features/settings/models/click_wheel_sensitivity.dart';
import 'package:classipod/features/settings/models/click_wheel_size.dart';
import 'package:classipod/features/settings/models/cover_flow_appearance.dart';
import 'package:classipod/features/settings/models/device_color.dart';
import 'package:classipod/features/settings/models/repeat_mode.dart';
import 'package:classipod/features/settings/models/settings_preferences_model.dart';
import 'package:classipod/features/settings/models/volume_mode.dart';
import 'package:classipod/features/settings/repository/settings_preferences_repository.dart';
import 'package:classipod/features/tutorial/controller/tutorial_controller.dart';
import 'package:cupertino_ui/cupertino_ui.dart' hide RepeatMode;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_taglib/flutter_taglib.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart';
import 'package:universal_html/html.dart';
import 'package:volume_controller/volume_controller.dart';

final settingsPreferencesControllerProvider =
    NotifierProvider<
      SettingsPreferencesControllerNotifier,
      SettingsPreferencesModel
    >(SettingsPreferencesControllerNotifier.new);

class SettingsPreferencesControllerNotifier
    extends Notifier<SettingsPreferencesModel> {
  SettingsPreferencesControllerNotifier() : super();

  @override
  SettingsPreferencesModel build() {
    final settingsPreferencesRepository = ref.read(
      settingsPreferencesRepositoryProvider,
    );
    return SettingsPreferencesModel(
      languageLocaleCode: settingsPreferencesRepository.getLanguageLocaleCode(),
      deviceColor: DeviceColor.fromName(
        settingsPreferencesRepository.getDeviceColor(),
      ),
      clickWheelSize: ClickWheelSize.values.byName(
        settingsPreferencesRepository.getClickWheelSize(),
      ),
      clickWheelSensitivity: ClickWheelSensitivity.values.byName(
        settingsPreferencesRepository.getClickWheelSensitivity(),
      ),
      isTouchScreenEnabled: settingsPreferencesRepository
          .getTouchScreenEnabled(),
      repeatMode: RepeatMode.values.byName(
        settingsPreferencesRepository.getRepeatMode(),
      ),
      vibrate: settingsPreferencesRepository.getVibrate(),
      clickWheelSound: settingsPreferencesRepository.getClickWheelSound(),
      volumeMode: VolumeMode.values.byName(
        settingsPreferencesRepository.getVolumeMode(),
      ),
      splitScreenEnabled: settingsPreferencesRepository.getSplitScreenEnabled(),
      immersiveMode: settingsPreferencesRepository.getImmersiveMode(),
      coverFlowAppearance: CoverFlowAppearance.fromName(
        settingsPreferencesRepository.getCoverFlowAppearance(),
      ),
      appTheme: AppTheme.fromName(settingsPreferencesRepository.getAppTheme()),
      showCoverFlowRatings: settingsPreferencesRepository
          .getShowCoverFlowRatings(),
      allowFileModification: settingsPreferencesRepository
          .getAllowFileModification(),
      crossfadeEnabled: settingsPreferencesRepository.getCrossfadeEnabled(),
    );
  }

  Future<void> setSystemUiMode() async {
    if (kIsWeb) {
      if (state.immersiveMode) {
        // ignore: unawaited_futures
        document.documentElement?.requestFullscreen();
      } else {
        document.exitFullscreen();
      }
    } else if (io.Platform.isAndroid || io.Platform.isIOS) {
      if (state.immersiveMode) {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    } else if (io.Platform.isMacOS ||
        io.Platform.isWindows ||
        io.Platform.isLinux) {
      await setDesktopFullscreen(state.immersiveMode);
    }
  }

  void setAudioSource({required bool isOnlineAudioSource}) {
    if (isOnlineAudioSource) {
      state = state.copyWith(fetchOnlineMusic: true);
    } else {
      state = state.copyWith(fetchOnlineMusic: false);
    }
  }

  Future<void> showAppTutorial() async {
    await ref.read(tutorialControllerProvider.notifier).resetTutorials();
    ref.read(routerProvider).goNamed(Routes.menu.name);
    Future.delayed(const Duration(milliseconds: 500), () {
      ref.read(tutorialControllerProvider.notifier).playMenuTutorial();
    });
  }

  Future<void> setInitialRepeatMode() async {
    switch (state.repeatMode) {
      case RepeatMode.off:
        await ref
            .read(audioPlayerServiceProvider.notifier)
            .setLoopMode(LoopMode.off);
        break;
      case RepeatMode.one:
        // in case app starts with repeat mode one, set the loop mode to all
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setRepeatMode(repeatModeName: RepeatMode.all.name);
        state = state.copyWith(repeatMode: RepeatMode.all);
      case RepeatMode.all:
        await ref
            .read(audioPlayerServiceProvider.notifier)
            .setLoopMode(LoopMode.all);
        break;
    }
  }

  Future<void> setLanguage(Locale locale) async {
    state = state.copyWith(languageLocaleCode: locale.languageCode);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setLanguageLocaleCode(languageLocaleCode: locale.languageCode);
  }

  Future<void> setDeviceColor(DeviceColor deviceColor) async {
    if (state.deviceColor == deviceColor) {
      return;
    }
    state = state.copyWith(deviceColor: deviceColor);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setDeviceColor(deviceColorName: deviceColor.name);
  }

  Future<void> toggleClickWheelSize() async {
    switch (state.clickWheelSize) {
      case ClickWheelSize.small:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setClickWheelSize(clickWheelSizeName: ClickWheelSize.medium.name);
        state = state.copyWith(clickWheelSize: ClickWheelSize.medium);
        break;
      case ClickWheelSize.medium:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setClickWheelSize(clickWheelSizeName: ClickWheelSize.large.name);
        state = state.copyWith(clickWheelSize: ClickWheelSize.large);
        break;
      case ClickWheelSize.large:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setClickWheelSize(clickWheelSizeName: ClickWheelSize.small.name);
        state = state.copyWith(clickWheelSize: ClickWheelSize.small);
        break;
    }
  }

  Future<void> toggleClickWheelSensitivity() async {
    switch (state.clickWheelSensitivity) {
      case ClickWheelSensitivity.veryLow:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setClickWheelSensitivity(
              clickWheelSensitivityName: ClickWheelSensitivity.low.name,
            );
        state = state.copyWith(
          clickWheelSensitivity: ClickWheelSensitivity.low,
        );
        break;
      case ClickWheelSensitivity.low:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setClickWheelSensitivity(
              clickWheelSensitivityName: ClickWheelSensitivity.medium.name,
            );
        state = state.copyWith(
          clickWheelSensitivity: ClickWheelSensitivity.medium,
        );
        break;
      case ClickWheelSensitivity.medium:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setClickWheelSensitivity(
              clickWheelSensitivityName: ClickWheelSensitivity.high.name,
            );
        state = state.copyWith(
          clickWheelSensitivity: ClickWheelSensitivity.high,
        );
        break;
      case ClickWheelSensitivity.high:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setClickWheelSensitivity(
              clickWheelSensitivityName: ClickWheelSensitivity.veryLow.name,
            );
        state = state.copyWith(
          clickWheelSensitivity: ClickWheelSensitivity.veryLow,
        );
        break;
    }
  }

  Future<void> toggleTouchScreen() async {
    state = state.copyWith(isTouchScreenEnabled: !state.isTouchScreenEnabled);

    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setTouchScreenEnabled(
          isTouchScreenEnabled: state.isTouchScreenEnabled,
        );
  }

  Future<void> toggleRepeatMode() async {
    switch (state.repeatMode) {
      case RepeatMode.off:
        state = state.copyWith(repeatMode: RepeatMode.one);
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setRepeatMode(repeatModeName: RepeatMode.one.name);
        break;
      case RepeatMode.one:
        state = state.copyWith(repeatMode: RepeatMode.all);
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setRepeatMode(repeatModeName: RepeatMode.all.name);
        break;
      case RepeatMode.all:
        state = state.copyWith(repeatMode: RepeatMode.off);
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setRepeatMode(repeatModeName: RepeatMode.off.name);
        break;
    }
    await ref
        .read(audioPlayerServiceProvider.notifier)
        .setLoopMode(state.repeatMode.toLoopMode());
  }

  Future<void> toggleVibrate() async {
    state = state.copyWith(vibrate: !state.vibrate);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setVibrate(isVibrateEnabled: state.vibrate);
  }

  Future<void> toggleClickWheelSound() async {
    state = state.copyWith(clickWheelSound: !state.clickWheelSound);

    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setClickWheelSound(isClickWheelSoundEnabled: state.clickWheelSound);
  }

  Future<void> toggleVolumeMode() async {
    switch (state.volumeMode) {
      case VolumeMode.app:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setVolumeMode(volumeModeName: VolumeMode.system.name);
        state = state.copyWith(volumeMode: VolumeMode.system);
        break;
      case VolumeMode.system:
        await ref
            .read(settingsPreferencesRepositoryProvider)
            .setVolumeMode(volumeModeName: VolumeMode.app.name);
        state = state.copyWith(volumeMode: VolumeMode.app);
        break;
    }
  }

  Future<void> toggleSplitScreen() async {
    state = state.copyWith(splitScreenEnabled: !state.splitScreenEnabled);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setSplitScreenEnabled(isSplitScreenEnabled: state.splitScreenEnabled);
  }

  Future<void> toggleCoverFlowAppearance() async {
    final appearance = state.coverFlowAppearance == CoverFlowAppearance.original
        ? CoverFlowAppearance.big
        : CoverFlowAppearance.original;
    state = state.copyWith(coverFlowAppearance: appearance);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setCoverFlowAppearance(appearance);
  }

  Future<void> toggleAppTheme() async {
    final AppTheme updatedTheme = state.appTheme == AppTheme.light
        ? AppTheme.dark
        : AppTheme.light;
    state = state.copyWith(appTheme: updatedTheme);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setAppTheme(appThemeName: updatedTheme.name);
  }

  Future<void> toggleImmersiveMode() async {
    state = state.copyWith(immersiveMode: !state.immersiveMode);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setImmersiveMode(isImmersiveModeEnabled: state.immersiveMode);
    await setSystemUiMode();
  }

  Future<void> toggleShowCoverFlowRatings() async {
    state = state.copyWith(showCoverFlowRatings: !state.showCoverFlowRatings);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setShowCoverFlowRatings(
          showCoverFlowRatings: state.showCoverFlowRatings,
        );
  }

  Future<void> toggleCrossfade() async {
    final enabled = !state.crossfadeEnabled;
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setCrossfadeEnabled(enabled: enabled);
    state = state.copyWith(crossfadeEnabled: enabled);
    await ref.read(libraryAudioHandlerProvider).setCrossfadeEnabled(enabled);
  }

  Future<void> toggleAllowFileModification() async {
    if (state.allowFileModification) {
      state = state.copyWith(allowFileModification: false);
      await ref
          .read(settingsPreferencesRepositoryProvider)
          .setAllowFileModification(allowFileModification: false);
      return;
    }

    if (io.Platform.isAndroid) {
      final songs = ref.read(filteredAudioFilesProvider).value ?? [];
      if (!songs.any((song) => song.isOnDevice)) return;

      final granted = await TagLibFile.pickSafDirectory();
      if (granted == null) return;
    }

    state = state.copyWith(allowFileModification: true);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setAllowFileModification(allowFileModification: true);
  }

  Future<void> rescanMusicFiles({bool clearPlaylists = false}) async {
    if (!state.fetchOnlineMusic) {
      ref.read(libraryRepositoryProvider).requestRescan();
    }
    if (clearPlaylists) {
      await Hive.box<PlaylistModel>(Constants.playlistBoxName).clear();
    }
    unawaited(
      ref.read(subsonicControllerProvider.notifier).refresh(clearArtwork: true),
    );
    _reloadLibrary();
  }

  Future<void> refreshLibrary() async {
    if (!state.fetchOnlineMusic) {
      ref.read(libraryRepositoryProvider).requestRefresh();
    }
    unawaited(ref.read(subsonicControllerProvider.notifier).refresh());
    _reloadLibrary();
  }

  void _reloadLibrary() {
    ref.read(libraryProgressProvider.notifier).report(const LibraryProgress());
    ref.invalidate(localLibraryProvider);
    ref.invalidate(audioFilesServiceProvider);
    ref.invalidate(splashControllerProvider);
    ref.read(routerProvider).goNamed(Routes.splash.name);
  }

  Future<void> resetSettings() async {
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setLanguageLocaleCode(languageLocaleCode: 'en');
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setDeviceColor(deviceColorName: DeviceColor.silver.name);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setTouchScreenEnabled(isTouchScreenEnabled: true);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setRepeatMode(repeatModeName: RepeatMode.off.name);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setVibrate(isVibrateEnabled: true);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setClickWheelSound(isClickWheelSoundEnabled: true);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setSplitScreenEnabled(isSplitScreenEnabled: true);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setImmersiveMode(isImmersiveModeEnabled: false);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setAppTheme(appThemeName: AppTheme.light.name);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setCoverFlowAppearance(CoverFlowAppearance.original);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setShowCoverFlowRatings(showCoverFlowRatings: false);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setAllowFileModification(allowFileModification: false);
    await ref
        .read(settingsPreferencesRepositoryProvider)
        .setCrossfadeEnabled(enabled: false);
    await ref.read(libraryAudioHandlerProvider).setCrossfadeEnabled(false);
    ref.invalidateSelf();
  }

  Future<void> increaseVolume() async {
    if (state.volumeMode == VolumeMode.app) {
      final handler = ref.read(libraryAudioHandlerProvider);
      final double currentVolume = handler.volume;
      if (currentVolume < 1) {
        await handler.setVolume(currentVolume + 0.05);
      }
    } else {
      final double currentVolume = await VolumeController.instance.getVolume();
      if (currentVolume < 1) {
        await VolumeController.instance.setVolume(
          (currentVolume + 0.05).clamp(0, 1),
        );
      }
    }
  }

  Future<void> decreaseVolume() async {
    if (state.volumeMode == VolumeMode.app) {
      final handler = ref.read(libraryAudioHandlerProvider);
      final double currentVolume = handler.volume;
      if (currentVolume > 0) {
        if (currentVolume <= 0.05) {
          await handler.setVolume(0);
        } else {
          await handler.setVolume(currentVolume - 0.05);
        }
      }
    } else {
      final double currentVolume = await VolumeController.instance.getVolume();
      if (currentVolume > 0) {
        await VolumeController.instance.setVolume(
          (currentVolume - 0.05).clamp(0, 1),
        );
      }
    }
  }
}
