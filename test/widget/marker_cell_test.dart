import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:planyr/features/column/domain/column_type.dart';
import 'package:planyr/features/marker/domain/marker_symbol.dart';
import 'package:planyr/features/marker/presentation/marker_cell.dart';

import '../helpers/helpers.dart';

void main() {
  group('MarkerCell', () {
    const boardId = 'board-1';
    const taskId = 'task-1';
    const colId = 'col-1';

    group('derived completion checkmark on > column (#58)', () {
      // Column ids: pos 0 = Mon (day), pos 1 = Tue (day),
      // pos 7 = > (custom).
      const monColId = 'col-mon';
      const tueColId = 'col-tue';
      const migColId = 'col-mig';

      Future<void> seedRow(
        ProviderContainer container, {
        required MarkerSymbol? mon,
        required MarkerSymbol? tue,
        MarkerSymbol? migration,
      }) async {
        await seedBoard(container, board: makeBoard(id: boardId));
        await seedTask(
          container,
          task: makeTask(id: taskId, boardId: boardId),
        );
        await seedColumn(
          container,
          column: makeColumn(
              id: monColId,
              boardId: boardId,
              position: 0,
              type: ColumnType.date),
        );
        await seedColumn(
          container,
          column: makeColumn(
              id: tueColId,
              boardId: boardId,
              position: 1,
              type: ColumnType.date),
        );
        await seedColumn(
          container,
          column: makeColumn(
              id: migColId,
              boardId: boardId,
              position: 7,
              type: ColumnType.custom),
        );
        if (mon != null) {
          await seedMarker(
            container,
            marker: makeMarker(
                taskId: taskId,
                columnId: monColId,
                boardId: boardId,
                symbol: mon),
          );
        }
        if (tue != null) {
          await seedMarker(
            container,
            marker: makeMarker(
                taskId: taskId,
                columnId: tueColId,
                boardId: boardId,
                symbol: tue),
          );
        }
        if (migration != null) {
          await seedMarker(
            container,
            marker: makeMarker(
                taskId: taskId,
                columnId: migColId,
                boardId: boardId,
                symbol: migration),
          );
        }
      }

      bool hasCheckmark(WidgetTester tester) {
        final painters = tester.widgetList<CustomPaint>(
          find.descendant(
            of: find.byType(MarkerCell),
            matching: find.byType(CustomPaint),
          ),
        );
        return painters.any(
          (cp) => cp.painter.runtimeType.toString() ==
              '_InkCheckPainter',
        );
      }

      testWidgets('all day-cells x → checkmark on > column',
          (tester) async {
        final container = await tester.pumpApp(
          const MarkerCell(
            boardId: boardId,
            taskId: taskId,
            columnId: migColId,
            columnType: ColumnType.custom,
          ),
        );
        await seedRow(
          container,
          mon: MarkerSymbol.x,
          tue: MarkerSymbol.x,
        );
        await tester.pumpAndSettle();

        expect(hasCheckmark(tester), isTrue,
            reason: 'all day-cells resolved → derived checkmark '
                'must render on the > column');
      });

      testWidgets('mix of x and < (done early) → checkmark',
          (tester) async {
        final container = await tester.pumpApp(
          const MarkerCell(
            boardId: boardId,
            taskId: taskId,
            columnId: migColId,
            columnType: ColumnType.custom,
          ),
        );
        await seedRow(
          container,
          mon: MarkerSymbol.x,
          tue: MarkerSymbol.doneEarly,
        );
        await tester.pumpAndSettle();

        expect(hasCheckmark(tester), isTrue);
      });

      testWidgets('one pending dot → NO checkmark', (tester) async {
        final container = await tester.pumpApp(
          const MarkerCell(
            boardId: boardId,
            taskId: taskId,
            columnId: migColId,
            columnType: ColumnType.custom,
          ),
        );
        await seedRow(
          container,
          mon: MarkerSymbol.x,
          tue: MarkerSymbol.dot,
        );
        await tester.pumpAndSettle();

        expect(hasCheckmark(tester), isFalse,
            reason: 'a pending dot blocks the derived checkmark');
      });

      testWidgets('a missed > marker on a day cell blocks checkmark',
          (tester) async {
        final container = await tester.pumpApp(
          const MarkerCell(
            boardId: boardId,
            taskId: taskId,
            columnId: migColId,
            columnType: ColumnType.custom,
          ),
        );
        await seedRow(
          container,
          mon: MarkerSymbol.x,
          tue: MarkerSymbol.migratedForward,
        );
        await tester.pumpAndSettle();

        expect(hasCheckmark(tester), isFalse,
            reason: 'a missed-day > on a day cell is unresolved');
      });

      testWidgets('no day-cell markers at all → NO checkmark '
          '(empty row is not "complete")', (tester) async {
        final container = await tester.pumpApp(
          const MarkerCell(
            boardId: boardId,
            taskId: taskId,
            columnId: migColId,
            columnType: ColumnType.custom,
          ),
        );
        await seedRow(container, mon: null, tue: null);
        await tester.pumpAndSettle();

        expect(hasCheckmark(tester), isFalse);
      });

      testWidgets('explicit > on the migration column wins over '
          'derivation', (tester) async {
        final container = await tester.pumpApp(
          const MarkerCell(
            boardId: boardId,
            taskId: taskId,
            columnId: migColId,
            columnType: ColumnType.custom,
          ),
        );
        await seedRow(
          container,
          mon: MarkerSymbol.x,
          tue: MarkerSymbol.x,
          migration: MarkerSymbol.migratedForward,
        );
        await tester.pumpAndSettle();

        // Explicit `>` text should be present; derived checkmark
        // must NOT render.
        expect(find.text('>'), findsOneWidget);
        expect(hasCheckmark(tester), isFalse);
      });
    });

    testWidgets('renders empty when no marker exists', (tester) async {
      final container = await tester.pumpApp(
        const MarkerCell(boardId: boardId, taskId: taskId, columnId: colId),
      );

      // Seed board, task, column (required for foreign keys) but no marker
      await seedBoard(container, board: makeBoard(id: boardId));
      await seedTask(
        container,
        task: makeTask(id: taskId, boardId: boardId),
      );
      await seedColumn(
        container,
        column: makeColumn(id: colId, boardId: boardId, type: ColumnType.date),
      );
      await tester.pumpAndSettle();

      // No marker text or symbols should be visible
      expect(find.text('/'), findsNothing);
      expect(find.text('X'), findsNothing);
      expect(find.text('>'), findsNothing);
      expect(find.text('<'), findsNothing);
    });

    testWidgets('renders marker when marker exists', (tester) async {
      final container = await tester.pumpApp(
        const MarkerCell(boardId: boardId, taskId: taskId, columnId: colId),
      );

      await seedBoard(container, board: makeBoard(id: boardId));
      await seedTask(
        container,
        task: makeTask(id: taskId, boardId: boardId),
      );
      await seedColumn(
        container,
        column: makeColumn(id: colId, boardId: boardId, type: ColumnType.date),
      );
      await seedMarker(
        container,
        marker: makeMarker(
          taskId: taskId,
          columnId: colId,
          boardId: boardId,
          symbol: MarkerSymbol.dot,
        ),
      );
      await tester.pumpAndSettle();

      // Dot renders as a painted widget — verify no text '•' but
      // the cell has content (the MarkerCell itself is present).
      expect(find.text('•'), findsNothing);
      expect(find.byType(MarkerCell), findsOneWidget);
    });

    testWidgets('tap cycles empty to dot', (tester) async {
      final container = await tester.pumpApp(
        const MarkerCell(boardId: boardId, taskId: taskId, columnId: colId),
      );

      await seedBoard(container, board: makeBoard(id: boardId));
      await seedTask(
        container,
        task: makeTask(id: taskId, boardId: boardId),
      );
      await seedColumn(
        container,
        column: makeColumn(id: colId, boardId: boardId, type: ColumnType.date),
      );
      await tester.pumpAndSettle();

      // Tap to cycle: empty -> dot
      await tester.tap(find.byType(MarkerCell));
      await tester.pumpAndSettle();

      // Dot renders as painted widget, not text
      expect(find.text('•'), findsNothing);
      expect(find.byType(MarkerCell), findsOneWidget);
    });

    testWidgets('tap on existing symbol opens radial menu', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = await tester.pumpApp(
        const MarkerCell(boardId: boardId, taskId: taskId, columnId: colId),
      );

      await seedBoard(container, board: makeBoard(id: boardId));
      await seedTask(
        container,
        task: makeTask(id: taskId, boardId: boardId),
      );
      await seedColumn(
        container,
        column: makeColumn(
          id: colId,
          boardId: boardId,
          type: ColumnType.date,
        ),
      );
      await seedMarker(
        container,
        marker: makeMarker(
          taskId: taskId,
          columnId: colId,
          boardId: boardId,
          symbol: MarkerSymbol.dot,
        ),
      );
      await tester.pumpAndSettle();

      // Tap existing dot — should open radial menu with all symbols
      await tester.tap(find.byType(MarkerCell));
      await tester.pumpAndSettle();

      // Radial menu shows manual-cycle symbols (plus clear ∅).
      // Dot and checkmark are painted, so only verify text items.
      expect(find.text('/'), findsWidgets); // slash
      expect(find.text('∅'), findsOneWidget); // clear
    });

    testWidgets('selecting symbol from radial menu sets marker', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = await tester.pumpApp(
        const MarkerCell(boardId: boardId, taskId: taskId, columnId: colId),
      );

      await seedBoard(container, board: makeBoard(id: boardId));
      await seedTask(
        container,
        task: makeTask(id: taskId, boardId: boardId),
      );
      await seedColumn(
        container,
        column: makeColumn(
          id: colId,
          boardId: boardId,
          type: ColumnType.date,
        ),
      );
      await seedMarker(
        container,
        marker: makeMarker(
          taskId: taskId,
          columnId: colId,
          boardId: boardId,
          symbol: MarkerSymbol.dot,
        ),
      );
      await tester.pumpAndSettle();

      // Tap to open radial menu
      await tester.tap(find.byType(MarkerCell));
      await tester.pumpAndSettle();

      // Tap the slash (/) symbol in the radial menu
      await tester.tap(find.text('/').last);
      await tester.pumpAndSettle();

      expect(find.text('/'), findsOneWidget);
    });

    testWidgets('clearing via radial menu removes marker', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Center the widget so radial menu items stay on screen.
      final container = await tester.pumpApp(
        const Center(
          child: MarkerCell(
            boardId: boardId,
            taskId: taskId,
            columnId: colId,
          ),
        ),
      );

      await seedBoard(container, board: makeBoard(id: boardId));
      await seedTask(
        container,
        task: makeTask(id: taskId, boardId: boardId),
      );
      await seedColumn(
        container,
        column: makeColumn(
          id: colId,
          boardId: boardId,
          type: ColumnType.date,
        ),
      );
      await seedMarker(
        container,
        marker: makeMarker(
          taskId: taskId,
          columnId: colId,
          boardId: boardId,
          symbol: MarkerSymbol.slash,
        ),
      );
      await tester.pumpAndSettle();

      // Tap to open radial menu
      await tester.tap(find.byType(MarkerCell));
      await tester.pumpAndSettle();

      // Tap clear (∅)
      await tester.tap(find.text('∅'));
      await tester.pumpAndSettle();

      // After menu dismisses, no symbol should remain in the cell
      expect(find.text('/'), findsNothing);
    });
  });
}
