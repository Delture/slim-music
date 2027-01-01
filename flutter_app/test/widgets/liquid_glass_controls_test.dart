import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_motion.dart';
import 'package:slim_music/src/theme/slim_theme.dart';
import 'package:slim_music/src/widgets/liquid_glass_controls.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

Widget _wrapApp({
  required Brightness brightness,
  required Widget body,
  bool disableAnimations = false,
}) {
  return MaterialApp(
    theme: buildSlimTheme(
      brightness: brightness,
      accent: AccentId.terracotta,
    ),
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(disableAnimations: disableAnimations),
        child: child!,
      );
    },
    home: Scaffold(
      backgroundColor: brightness == Brightness.dark
          ? const Color(0xFF1F1F1F)
          : const Color(0xFFF5F5F7),
      body: Center(child: body),
    ),
  );
}

void main() {
  group('LiquidGlassIconButton 轻量微光学管线', () {
    for (final brightness in Brightness.values) {
      testWidgets(
        '默认模式使用 GlassRecipe 双层底与微光学画笔，不重复挂载 LiquidGlassSurface（${brightness.name}）',
        (tester) async {
          var taps = 0;
          await tester.pumpWidget(
            _wrapApp(
              brightness: brightness,
              body: LiquidGlassIconButton(
                icon: Icons.play_arrow_rounded,
                tooltip: '播放',
                semanticLabel: '播放歌曲',
                active: true,
                onPressed: () => taps++,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final buttonFinder = find.byType(LiquidGlassIconButton);
          expect(tester.getSize(buttonFinder), const Size(40, 40));

          // 默认轻量模式不创建 LiquidGlassSurface（避免共享背景纹理额外开销）。
          expect(
            find.descendant(
              of: buttonFinder,
              matching: find.byType(LiquidGlassSurface),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: buttonFinder,
              matching: find.byType(BackdropFilter),
            ),
            findsOneWidget,
          );

          // 玻璃底色与顶部高光/冷暖过渡分层绘制（不再因同 BoxDecoration 中 color+gradient 导致底色被忽略）。
          final customPaint = tester.widget<CustomPaint>(
            find
                .descendant(
                  of: buttonFinder,
                  matching: find.byWidgetPredicate(
                    (w) =>
                        w is CustomPaint &&
                        w.foregroundPainter != null &&
                        w.child is DecoratedBox,
                  ),
                )
                .first,
          );
          expect(customPaint.foregroundPainter, isNotNull);

          final tintBox = customPaint.child! as DecoratedBox;
          final tintDeco = tintBox.decoration as BoxDecoration;
          expect(tintDeco.color, isNotNull);
          expect(tintDeco.gradient, isNull);
          expect(tintDeco.color!.a, inInclusiveRange(0.40, 0.60));

          final palette = SlimPalette.resolve(
            brightness: brightness,
            accent: AccentId.terracotta,
            glassMode: GlassRenderMode.auto,
          );
          final expectedRecipe = palette
              .glassRecipeFor(GlassMaterialTier.icon)
              .withAccentTint(palette.accent, strength: 0.24);
          expect(tintDeco.color, expectedRecipe.tint);
          final baseTint = palette.glassRecipeFor(GlassMaterialTier.icon).tint;
          if (brightness == Brightness.light) {
            expect(baseTint.r, closeTo(1.0, 0.01));
            expect(tintDeco.color!.toARGB32(), isNot(0xFFFFFFFF));
          } else {
            expect(baseTint.r, closeTo(40 / 255, 0.01));
            // 激活态混入强调色后偏暖，避免死灰块。
            expect(tintDeco.color!.r, greaterThan(baseTint.r));
          }

          final gradientBox = tintBox.child! as DecoratedBox;
          final gradientDeco = gradientBox.decoration as BoxDecoration;
          final gradient = gradientDeco.gradient! as LinearGradient;
          expect(gradient.colors, hasLength(4));
          expect(gradient.stops, const <double>[0.0, 0.36, 0.72, 1.0]);

          // 激活态图标采用主题强调色。
          final icon = tester.widget<Icon>(find.byIcon(Icons.play_arrow_rounded));
          expect(icon.color, palette.accent);

          await tester.tap(buttonFinder);
          expect(taps, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('悬停/按压交互触发追光与微缩放，disableAnimations 下跳过缩放且仍可点击', (
      tester,
    ) async {
      var taps = 0;

      await tester.pumpWidget(
        _wrapApp(
          brightness: Brightness.light,
          body: LiquidGlassIconButton(
            icon: Icons.favorite_rounded,
            semanticLabel: '喜欢',
            onPressed: () => taps++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final buttonFinder = find.byType(LiquidGlassIconButton);
      CustomPainter painterOf() {
        final cp = tester.widget<CustomPaint>(
          find
              .descendant(
                of: buttonFinder,
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is CustomPaint &&
                      w.foregroundPainter != null &&
                      w.child is DecoratedBox,
                ),
              )
              .first,
        );
        return cp.foregroundPainter!;
      }

      double currentScale() {
        final transform = tester.widget<Transform>(
          find
              .descendant(
                of: find.byType(SlimPressable),
                matching: find.byType(Transform),
              )
              .first,
        );
        return transform.transform.storage[0];
      }

      final beforeHoverPainter = painterOf();

      // 鼠标移入触发悬停追光动画（正常动效）。
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await tester.pump();
      await mouse.moveTo(tester.getCenter(buttonFinder));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));

      expect(identical(beforeHoverPainter, painterOf()), isFalse);

      // 按压触发微缩放与追光增强，松开回弹并派发点击。
      final down = await tester.startGesture(tester.getCenter(buttonFinder));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(currentScale(), lessThan(0.99));
      await down.up();
      await tester.pumpAndSettle();
      expect(currentScale(), closeTo(1.0, 0.001));
      expect(taps, 1);

      // disableAnimations：按压保持 1.0 不缩放，仍正常响应点击。
      await tester.pumpWidget(
        _wrapApp(
          brightness: Brightness.light,
          disableAnimations: true,
          body: LiquidGlassIconButton(
            icon: Icons.favorite_rounded,
            semanticLabel: '喜欢',
            onPressed: () => taps++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final down2 = await tester.startGesture(
        tester.getCenter(find.byType(LiquidGlassIconButton)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(currentScale(), closeTo(1.0, 0.001));
      await down2.up();
      await tester.pump();
      expect(taps, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Semantics 契约完整：button/enabled/label/value/toggled/expanded 与禁用态', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        var taps = 0;
        await tester.pumpWidget(
          _wrapApp(
            brightness: Brightness.light,
            body: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                LiquidGlassIconButton(
                  key: const Key('queue-btn'),
                  icon: Icons.queue_music_rounded,
                  tooltip: '播放队列',
                  semanticLabel: '展开播放队列',
                  semanticValue: '3 首',
                  toggled: true,
                  expanded: true,
                  active: true,
                  onPressed: () => taps++,
                ),
                const SizedBox(width: 8),
                const LiquidGlassIconButton(
                  key: Key('disabled-btn'),
                  icon: Icons.shuffle_rounded,
                  tooltip: '随机已禁用',
                  onPressed: null,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final node = tester.getSemantics(find.byKey(const Key('queue-btn')));
        expect(node.label, '展开播放队列');
        expect(node.value, '3 首');
        expect(node.flagsCollection.isButton, isTrue);
        expect(node.flagsCollection.isEnabled, ui.Tristate.isTrue);
        expect(node.flagsCollection.isToggled, ui.Tristate.isTrue);
        expect(node.flagsCollection.isExpanded, ui.Tristate.isTrue);
        expect(
          node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          isTrue,
        );

        final disabledNode = tester.getSemantics(
          find.byKey(const Key('disabled-btn')),
        );
        expect(disabledNode.label, '随机已禁用');
        expect(disabledNode.flagsCollection.isButton, isTrue);
        expect(disabledNode.flagsCollection.isEnabled, ui.Tristate.isFalse);
        expect(
          disabledNode.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          isFalse,
        );

        await tester.tap(find.byKey(const Key('disabled-btn')));
        await tester.tap(find.byKey(const Key('queue-btn')));
        expect(taps, 1);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
    });
  });

  group('LiquidGlassIconGroup 与 enhanceBackdrop 组合', () {
    testWidgets('组内图标按钮自动退化为轻量内高光态，整个胶囊仅一次 BackdropFilter', (
      tester,
    ) async {
      var prevTaps = 0;
      var nextTaps = 0;

      await tester.pumpWidget(
        _wrapApp(
          brightness: Brightness.dark,
          body: LiquidGlassIconGroup(
            semanticLabel: '切歌控制',
            children: [
              LiquidGlassIconButton(
                icon: Icons.skip_previous_rounded,
                tooltip: '上一首',
                onPressed: () => prevTaps++,
              ),
              LiquidGlassIconButton(
                icon: Icons.skip_next_rounded,
                tooltip: '下一首',
                active: true,
                onPressed: () => nextTaps++,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final groupFinder = find.byType(LiquidGlassIconGroup);
      expect(groupFinder, findsOneWidget);
      expect(tester.getSize(groupFinder).height, 40);

      // 外层组玻璃仅一层 BackdropFilter，内部按钮不再叠第二层玻璃或模糊。
      expect(
        find.descendant(of: groupFinder, matching: find.byType(BackdropFilter)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: groupFinder,
          matching: find.byType(LiquidGlassSurface),
        ),
        findsNothing,
      );

      await tester.tap(find.byTooltip('上一首'));
      await tester.tap(find.byTooltip('下一首'));
      expect(prevTaps, 1);
      expect(nextTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('enhanceBackdrop=true 复用 LiquidGlassSurface（支持 pill 形态与强调染色）', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapApp(
          brightness: Brightness.light,
          body: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LiquidGlassIconButton(
                key: const Key('enhanced-single'),
                icon: Icons.volume_up_rounded,
                shape: LiquidGlassControlShape.pill,
                active: true,
                enhanceBackdrop: true,
                onPressed: () {},
              ),
              const SizedBox(height: 12),
              LiquidGlassIconGroup(
                key: const Key('enhanced-group'),
                enhanceBackdrop: true,
                children: [
                  LiquidGlassIconButton(
                    icon: Icons.repeat_rounded,
                    tooltip: '循环',
                    onPressed: () {},
                  ),
                  LiquidGlassIconButton(
                    icon: Icons.shuffle_rounded,
                    tooltip: '随机',
                    onPressed: () {},
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final singleFinder = find.descendant(
        of: find.byKey(const Key('enhanced-single')),
        matching: find.byType(LiquidGlassSurface),
      );
      expect(singleFinder, findsOneWidget);
      final singleSurface = tester.widget<LiquidGlassSurface>(singleFinder);
      expect(singleSurface.variant, LiquidGlassVariant.pill);
      expect(singleSurface.accentTint, isTrue);
      expect(singleSurface.trackPointer, isFalse);

      final groupFinder = find.descendant(
        of: find.byKey(const Key('enhanced-group')),
        matching: find.byType(LiquidGlassSurface),
      );
      expect(groupFinder, findsOneWidget);
      final groupSurface = tester.widget<LiquidGlassSurface>(groupFinder);
      expect(groupSurface.variant, LiquidGlassVariant.pill);
      expect(groupSurface.trackPointer, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('支持自定义 child、自定义圆角与关闭悬浮投影', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          brightness: Brightness.light,
          body: LiquidGlassIconButton(
            size: 36,
            elevated: false,
            shape: LiquidGlassControlShape.pill,
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            semanticLabel: '自定义图标',
            onPressed: () {},
            child: const Text('♪', style: TextStyle(fontSize: 16)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(LiquidGlassIconButton)), const Size(36, 36));
      final outerBox = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(LiquidGlassIconButton),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is DecoratedBox &&
                    w.decoration is BoxDecoration &&
                    (w.decoration as BoxDecoration).boxShadow != null,
              ),
            )
            .first,
      );
      final deco = outerBox.decoration as BoxDecoration;
      expect(deco.boxShadow, isEmpty);
      expect(deco.borderRadius, const BorderRadius.all(Radius.circular(12)));
      expect(find.text('♪'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
