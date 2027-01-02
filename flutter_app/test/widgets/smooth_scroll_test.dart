import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/widgets/smooth_scroll.dart';

void main() {
  group('SlimScrollController 桌面端丝滑物理滚轮平滑滚动', () {
    testWidgets('Windows 鼠标滚轮平滑滑动而非一帧瞬移，连续滚轮平滑累加且无过冲', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final controller = SlimScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(800, 600)),
            child: ListView.builder(
              controller: controller,
              itemExtent: 50,
              itemCount: 80,
              itemBuilder: (_, i) => Text('Item $i'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.offset, 0.0);

      final center = tester.getCenter(find.byType(ListView));
      // 模拟单次鼠标滚轮向下滚动 120px
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, 120),
          kind: PointerDeviceKind.mouse,
        ),
      );

      // 推进 1 帧（16ms）：应已起步平滑滑动，而非直接瞬移到 120px
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      final earlyOffset = controller.offset;
      expect(earlyOffset, greaterThan(0.0));
      expect(earlyOffset, lessThan(110.0));

      // 中途再次拨动滚轮 +120px：目标累加到 240px，过程单调递增无过冲
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, 120),
          kind: PointerDeviceKind.mouse,
        ),
      );

      var prev = earlyOffset;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(controller.offset, greaterThanOrEqualTo(prev - 0.01));
        expect(controller.offset, lessThanOrEqualTo(240.5));
        prev = controller.offset;
      }

      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(240.0, 0.5));

      // 反向滚轮 -100px：平滑滚回至 140px
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, -100),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(controller.offset, lessThan(240.0));
      expect(controller.offset, greaterThan(145.0));

      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(140.0, 0.5));
    });

    testWidgets('触及顶部/底部边界时安全夹紧并停稳不反弹', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final controller = SlimScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 400,
              height: 300,
              child: ListView.builder(
                controller: controller,
                itemExtent: 50,
                itemCount: 10, // 总高 500，maxScrollExtent = 200
                itemBuilder: (_, i) => Text('Row $i'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final center = tester.getCenter(find.byType(ListView));
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, 600),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(200.0, 0.5));

      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, -600),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(0.0, 0.5));
    });

    testWidgets('系统开启 disableAnimations 时直接按原生滚轮即时定位', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final controller = SlimScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(800, 600),
              disableAnimations: true,
            ),
            child: ListView.builder(
              controller: controller,
              itemExtent: 50,
              itemCount: 40,
              itemBuilder: (_, i) => Text('Item $i'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final center = tester.getCenter(find.byType(ListView));
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, 120),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump();
      expect(controller.offset, closeTo(120.0, 0.5));
    });
  });
}
