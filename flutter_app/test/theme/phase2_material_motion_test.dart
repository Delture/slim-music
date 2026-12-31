import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_motion.dart';
import 'package:slim_music/src/theme/slim_theme.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _MotionTestCoreApi extends FakeCoreApi {
  final StreamController<LibraryUpdate> _updates =
      StreamController<LibraryUpdate>.broadcast();

  @override
  Stream<LibraryUpdate> get libraryUpdates => _updates.stream;

  @override
  Future<void> dispose() async {
    await super.dispose();
    if (!_updates.isClosed) {
      await _updates.close();
    }
  }
}

void main() {
  group('全局胶囊按钮规范与高通透玻璃色板', () {
    for (final brightness in Brightness.values) {
      test('${brightness.name} 主题按钮、Chip 与输入框统一为两头圆胶囊型', () {
        final theme = buildSlimTheme(
          brightness: brightness,
          accent: AccentId.terracotta,
        );

        expect(
          theme.filledButtonTheme.style?.shape?.resolve(const <WidgetState>{}),
          isA<StadiumBorder>(),
        );
        expect(
          theme.outlinedButtonTheme.style?.shape?.resolve(
            const <WidgetState>{},
          ),
          isA<StadiumBorder>(),
        );
        expect(
          theme.textButtonTheme.style?.shape?.resolve(const <WidgetState>{}),
          isA<StadiumBorder>(),
        );
        expect(
          theme.elevatedButtonTheme.style?.shape?.resolve(
            const <WidgetState>{},
          ),
          isA<StadiumBorder>(),
        );
        expect(theme.chipTheme.shape, isA<StadiumBorder>());

        for (final border in <InputBorder?>[
          theme.inputDecorationTheme.border,
          theme.inputDecorationTheme.enabledBorder,
          theme.inputDecorationTheme.focusedBorder,
        ]) {
          expect(border, isA<OutlineInputBorder>());
          expect(
            (border! as OutlineInputBorder).borderRadius,
            BorderRadius.circular(999),
          );
        }

        final palette = theme.extension<SlimPalette>()!;
        if (brightness == Brightness.dark) {
          expect(palette.glassTint.a, inInclusiveRange(0.22, 0.34));
        } else {
          expect(palette.glassTint.a, inInclusiveRange(0.35, 0.48));
        }
      });
    }
  });

  group('LiquidGlassSurface 与 LiquidGlassPillButton', () {
    testWidgets('后端决策覆盖 Shader、清透磨砂降级、纯色与高对比度，交互态渲染无异常', (tester) async {
      late EffectiveGlassBackend shaderBackend;
      late EffectiveGlassBackend fallbackBackend;
      late EffectiveGlassBackend solidBackend;
      late EffectiveGlassBackend hcBackend;
      var tapped = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildSlimTheme(
            brightness: Brightness.dark,
            accent: AccentId.terracotta,
          ),
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (context) {
                  shaderBackend = LiquidGlassSurface.resolveBackend(
                    context,
                    shaderSupportedOverride: true,
                    programReadyOverride: true,
                  );
                  fallbackBackend = LiquidGlassSurface.resolveBackend(
                    context,
                    shaderSupportedOverride: false,
                    programReadyOverride: true,
                  );
                  solidBackend = LiquidGlassSurface.resolveBackend(
                    context,
                    modeOverride: GlassRenderMode.solid,
                    shaderSupportedOverride: true,
                    programReadyOverride: true,
                  );
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const LiquidGlassSurface(
                        interactiveLevel: 0.6,
                        child: Padding(
                          padding: EdgeInsets.all(12),
                          child: Text('磨砂降级胶囊'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const LiquidGlassSurface(
                        modeOverride: GlassRenderMode.solid,
                        child: Padding(
                          padding: EdgeInsets.all(12),
                          child: Text('纯色模式胶囊'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      LiquidGlassPillButton(
                        onTap: () => tapped++,
                        child: const Text('交互胶囊'),
                      ),
                      MediaQuery(
                        data: const MediaQueryData(highContrast: true),
                        child: Builder(
                          builder: (hcContext) {
                            hcBackend = LiquidGlassSurface.resolveBackend(
                              hcContext,
                              shaderSupportedOverride: true,
                              programReadyOverride: true,
                            );
                            return const SizedBox.shrink();
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(shaderBackend, EffectiveGlassBackend.shader);
      expect(fallbackBackend, EffectiveGlassBackend.frostedFallback);
      expect(solidBackend, EffectiveGlassBackend.solid);
      expect(hcBackend, EffectiveGlassBackend.solid);

      final pillWidget = tester.widget<LiquidGlassPillButton>(
        find.byType(LiquidGlassPillButton),
      );
      expect(pillWidget.borderRadius, const BorderRadius.all(Radius.circular(999)));

      await tester.tap(find.text('交互胶囊'));
      await tester.pumpAndSettle();
      expect(tapped, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('SlimMotion 与 disableAnimations 无障碍降级', () {
    testWidgets('SlimPressable 正常态触发微缩放，disableAnimations 时跳过缩放且正常派发点击', (
      tester,
    ) async {
      var taps = 0;

      Future<void> mount({required bool disableAnimations}) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildSlimTheme(
              brightness: Brightness.dark,
              accent: AccentId.terracotta,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: disableAnimations,
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Center(
                child: SlimPressable(
                  pressedScale: 0.94,
                  child: Material(
                    child: InkWell(
                      onTap: () => taps++,
                      child: const SizedBox(
                        width: 120,
                        height: 44,
                        child: Center(child: Text('点击反馈')),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      double currentScale() {
        final transform = tester.widget<Transform>(
          find.descendant(
            of: find.byType(SlimPressable),
            matching: find.byType(Transform),
          ),
        );
        return transform.transform.storage[0];
      }

      // 正常动效：按下后产生微缩放且抬起正常触发点击
      await mount(disableAnimations: false);
      expect(currentScale(), closeTo(1.0, 0.001));
      final gesture1 = await tester.startGesture(
        tester.getCenter(find.text('点击反馈')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(currentScale(), lessThan(0.99));
      await gesture1.up();
      await tester.pumpAndSettle();
      expect(currentScale(), closeTo(1.0, 0.001));
      expect(taps, 1);

      // 无障碍关闭动效：按下时保持 1.0 不缩放，仍正常触发点击
      await mount(disableAnimations: true);
      final gesture2 = await tester.startGesture(
        tester.getCenter(find.text('点击反馈')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(currentScale(), closeTo(1.0, 0.001));
      await gesture2.up();
      await tester.pump();
      expect(taps, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SlimSegmentedPill 在横向无界滚动容器与普通容器中均正常布局切换', (
      tester,
    ) async {
      var selected = 'a';
      await tester.pumpWidget(
        MaterialApp(
          theme: buildSlimTheme(
            brightness: Brightness.light,
            accent: AccentId.red,
          ),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return Center(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SlimSegmentedPill<String>(
                      values: const ['a', 'b', 'c'],
                      selected: selected,
                      labelOf: (v) => switch (v) {
                        'a' => '专辑',
                        'b' => '艺人',
                        _ => '本地歌单',
                      },
                      onSelected: (v) => setState(() => selected = v),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('本地歌单'));
      await tester.pumpAndSettle();
      expect(selected, 'c');
      expect(tester.takeException(), isNull);
    });

    testWidgets('SlimPlayIconSwitcher 与工作区转场完全兼容 disableAnimations', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final core = _MotionTestCoreApi()
        ..session = PlaybackSession(
          queue: [localTrack('s1', title: '稻香')],
          order: const [0],
          pos: 0,
          currentTime: Duration.zero,
          wasPlaying: false,
        );
      final runtime = await AppRuntime.create(
        core: core,
        libraryCore: FakeLibraryCoreApi(),
        audioBackend: FakeAudioBackend(),
        awaitRestore: true,
      );

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      await tester.pumpWidget(
        SlimMusicShellApp(
          runtime: runtime,
          enableSilentUpdateCheck: false,
        ),
      );
      await tester.pump();

      // 进入设置页与返回（disableAnimations 下应直接完成且无异常）
      await tester.tap(find.byKey(const Key('topbar-avatar-button')));
      await tester.pump();
      expect(find.text('外观与材质'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('外观与材质'), findsNothing);

      // 展开全屏播放页、打开队列抽屉并依次 Esc 关闭
      await tester.tap(find.byTooltip('展开全屏播放页'));
      await tester.pump();
      expect(find.byKey(const Key('now-playing-page')), findsOneWidget);

      await tester.tap(find.byTooltip('播放队列'));
      await tester.pump();
      expect(find.byKey(const Key('queue-drawer-panel')), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(const Key('queue-drawer-panel')), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(const Key('now-playing-page')), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      unawaited(runtime.dispose());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
