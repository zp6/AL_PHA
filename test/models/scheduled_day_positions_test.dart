import 'package:flutter_test/flutter_test.dart';

import 'package:planyr/features/board/presentation/board_grid_body.dart';
import 'package:planyr/features/column/domain/board_column.dart';
import 'package:planyr/features/column/domain/column_type.dart';
import 'package:planyr/features/marker/domain/marker.dart';
import 'package:planyr/features/marker/domain/marker_symbol.dart';

/// Regression for #118. The "Scheduled Days" picker used to seed
/// from any marker, including the `<` markers that
/// `_autoFillDoneEarly` generates after marking a task `x` earlier
/// in the week. Result: opening the detail sheet on a task with
/// Mon=x, Fri=<, Sat=< would show Fri+Sat highlighted as
/// "scheduled," misleading the user into thinking the app had
/// somehow set Fri+Sat as scheduled days they didn't request.
///
/// Post-fix: only `dot` and `event` markers count — those represent
/// future intent. State-of-action markers (`<`, `>`, `/`, `x`)
/// stay out of the picker seed.

const _taskId = 't1';

BoardColumn _col(String id, int position, ColumnType type) => BoardColumn(
  id: id,
  boardId: 'b1',
  label: id,
  position: position,
  type: type,
);

Marker _marker(String columnId, MarkerSymbol symbol) => Marker(
  id: 'm-$columnId',
  taskId: _taskId,
  columnId: columnId,
  boardId: 'b1',
  symbol: symbol,
  updatedAt: DateTime.utc(2026, 5, 15),
);

Map<String, Marker> _markerMap(Iterable<Marker> ms) => {
  for (final m in ms) '${m.taskId}_${m.columnId}': m,
};

void main() {
  final mon = _col('mon', 0, ColumnType.date);
  final tue = _col('tue', 1, ColumnType.date);
  final wed = _col('wed', 2, ColumnType.date);
  final thu = _col('thu', 3, ColumnType.date);
  final fri = _col('fri', 4, ColumnType.date);
  final sat = _col('sat', 5, ColumnType.date);
  final sun = _col('sun', 6, ColumnType.date);
  final mig = _col('mig', 7, ColumnType.custom);
  final weekCols = [mon, tue, wed, thu, fri, sat, sun, mig];

  group('scheduledDayPositionsFrom', () {
    test('dots on Fri+Sat → picker shows Fri+Sat', () {
      final positions = scheduledDayPositionsFrom(
        taskId: _taskId,
        columns: weekCols,
        markers: _markerMap([
          _marker('fri', MarkerSymbol.dot),
          _marker('sat', MarkerSymbol.dot),
        ]),
      );
      expect(positions, {4, 5});
    });

    test('done-early markers on Fri+Sat → picker shows empty (#118)', () {
      // The exact scenario the bug was reported on: user placed
      // dots, marked task x earlier in the week, dots auto-converted
      // to <. The < markers must NOT pre-populate the picker.
      final positions = scheduledDayPositionsFrom(
        taskId: _taskId,
        columns: weekCols,
        markers: _markerMap([
          _marker('mon', MarkerSymbol.x),
          _marker('fri', MarkerSymbol.doneEarly),
          _marker('sat', MarkerSymbol.doneEarly),
        ]),
      );
      expect(
        positions,
        isEmpty,
        reason:
            '< markers are historical state of completion, '
            'NOT future intent — the picker must not treat them '
            'as scheduled days',
      );
    });

    test('mixed: dot on Fri, < on Sat → picker shows Fri only', () {
      final positions = scheduledDayPositionsFrom(
        taskId: _taskId,
        columns: weekCols,
        markers: _markerMap([
          _marker('fri', MarkerSymbol.dot),
          _marker('sat', MarkerSymbol.doneEarly),
        ]),
      );
      expect(positions, {4});
    });

    test('event markers ARE scheduled (events follow the same '
        'future-intent semantic as dots)', () {
      final positions = scheduledDayPositionsFrom(
        taskId: _taskId,
        columns: weekCols,
        markers: _markerMap([
          _marker('wed', MarkerSymbol.event),
          _marker('fri', MarkerSymbol.event),
        ]),
      );
      expect(positions, {2, 4});
    });

    test('x, >, / are NOT scheduled', () {
      final positions = scheduledDayPositionsFrom(
        taskId: _taskId,
        columns: weekCols,
        markers: _markerMap([
          _marker('mon', MarkerSymbol.x),
          _marker('tue', MarkerSymbol.migratedForward),
          _marker('wed', MarkerSymbol.slash),
        ]),
      );
      expect(positions, isEmpty);
    });

    test('migration column is ignored even if it has a marker', () {
      // `>` on the migration column is the recurring-task auto-
      // migrate signal. It must never appear in Scheduled Days
      // (the picker is for day-of-week, not the migration column).
      final positions = scheduledDayPositionsFrom(
        taskId: _taskId,
        columns: weekCols,
        markers: _markerMap([
          _marker('mig', MarkerSymbol.migratedForward),
          _marker('fri', MarkerSymbol.dot),
        ]),
      );
      expect(positions, {4});
    });

    test('markers belonging to a different task are ignored', () {
      // Map keys are `<taskId>_<columnId>` — defensive check that
      // the helper actually keys by the requested task and doesn't
      // accidentally pick up a sibling task's dot.
      final positions = scheduledDayPositionsFrom(
        taskId: _taskId,
        columns: weekCols,
        markers: {
          'other-task_fri': Marker(
            id: 'm-other',
            taskId: 'other-task',
            columnId: 'fri',
            boardId: 'b1',
            symbol: MarkerSymbol.dot,
            updatedAt: DateTime.utc(2026, 5, 15),
          ),
        },
      );
      expect(positions, isEmpty);
    });
  });
}
