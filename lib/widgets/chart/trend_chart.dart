import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// One point on the spending trend: a day or a month, and what it totals.
class TrendPoint {
  const TrendPoint({required this.date, required this.total});

  final DateTime date;
  final double total;
}

/// The spending trend, and what any point on it refers to.
///
/// A line with no readout can only be looked at. Touching it names the day
/// or month under your finger and the figure there, because "spending rose
/// around the middle of the month" is only useful once you know which day
/// that was.
///
/// Two series come through here and they do not mean the same thing, so
/// the readout says which: all-time points are each month's own total,
/// while this month's points are a running total to that day. [cumulative]
/// is what picks the wording — "Rs 4,210 by 9 December" rather than
/// "Rs 4,210 in December".
class TrendChart extends StatefulWidget {
  const TrendChart({
    super.key,
    required this.points,
    // Taller than the plot alone needs: the readout above it is part of
    // the chart, not a caption bolted on.
    this.height = 214,
    this.label,
    this.cumulative = false,
  });

  final List<TrendPoint> points;
  final double height;
  final String? label;

  /// Whether each total is a running sum rather than that period's own.
  final bool cumulative;

  @override
  State<TrendChart> createState() => _TrendChartState();
}

class _TrendChartState extends State<TrendChart> {
  /// Which point the reader has picked out. Null means the latest one,
  /// which is the figure they would have wanted anyway.
  int? _touched;

  static final _day = DateFormat('d MMMM');
  static final _month = DateFormat('MMMM yyyy');
  static final _amount = NumberFormat.decimalPattern('en_IN');

  List<TrendPoint> get _points => [
    for (final point in widget.points)
      if (point.total >= 0) point,
  ];

  /// Which point a touch at [dx] across a plot [width] wide is nearest.
  ///
  /// Nearest rather than exact: the line is two pixels wide and a
  /// fingertip is not, so asking someone to hit it would be asking them to
  /// miss.
  void _touch(double dx, double width, int count) {
    if (count < 2 || width <= 0) return;
    final fraction = (dx / width).clamp(0.0, 1.0);
    final index = (fraction * (count - 1)).round();
    if (index == _touched) return;
    setState(() => _touched = index);
  }

  String _readout(TrendPoint point) {
    final figure = 'Rs ${_amount.format(point.total.round())}';
    if (!widget.cumulative) return '$figure in ${_month.format(point.date)}';
    return '$figure by ${_day.format(point.date)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final points = _points;
    final selected = points.isEmpty
        ? null
        : points[(_touched ?? points.length - 1).clamp(0, points.length - 1)];

    return Container(
      height: widget.height,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.label != null) ...[
            Text(
              widget.label!,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (selected != null && points.length >= 2) ...[
            Text(
              _readout(selected),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: _touched == null ? scheme.onSurfaceVariant : null,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _touched == null
                  ? 'Touch the line for another day'
                  : widget.cumulative
                  ? 'Spent so far that day'
                  : 'That month in full',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
          ],
          Expanded(
            child: points.length < 2
                ? Center(
                    child: Text(
                      'Add more expenses to see a trend',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.maxWidth;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (details) => _touch(
                          details.localPosition.dx,
                          width,
                          points.length,
                        ),
                        onHorizontalDragStart: (details) => _touch(
                          details.localPosition.dx,
                          width,
                          points.length,
                        ),
                        onHorizontalDragUpdate: (details) => _touch(
                          details.localPosition.dx,
                          width,
                          points.length,
                        ),
                        child: Semantics(
                          label: selected == null
                              ? 'Spending trend'
                              : 'Spending trend, ${_readout(selected)}',
                          child: CustomPaint(
                            painter: _TrendPainter(
                              points: points,
                              selected: _touched,
                              strokeColor: scheme.primary,
                              gridColor: scheme.onSurfaceVariant.withValues(
                                alpha: 0.18,
                              ),
                              fillColor: scheme.primary.withValues(alpha: 0.18),
                            ),
                            child: const SizedBox.expand(),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _TrendPainter extends CustomPainter {
  _TrendPainter({
    required this.points,
    required this.selected,
    required this.strokeColor,
    required this.gridColor,
    required this.fillColor,
  });

  final List<TrendPoint> points;
  final int? selected;
  final Color strokeColor;
  final Color gridColor;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;

    final gridPaint = Paint()
      ..color = gridColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    const gridLines = 4;
    for (var i = 1; i <= gridLines; i++) {
      final y = size.height * (i / (gridLines + 1));
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final minY = points.fold<double>(
      double.infinity,
      (m, p) => p.total < m ? p.total : m,
    );
    final maxY = points.fold<double>(0, (m, p) => p.total > m ? p.total : m);
    final range = (maxY - minY).abs();
    final padding = range == 0 ? (maxY == 0 ? 1.0 : maxY * 0.1) : range * 0.12;
    final low = (minY - padding).clamp(0.0, double.infinity);
    final high = (maxY + padding).clamp(low + 1e-9, double.infinity);

    double normY(double y) => ((y - low) / (high - low)).clamp(0.0, 1.0);

    // Even spacing across available width (prevents vertical-line collapse)
    double xForIndex(int i) {
      final denom = points.length - 1;
      return denom == 0 ? 0.0 : (i / denom) * size.width;
    }

    double yForValue(double v) => size.height - normY(v) * size.height;

    final linePath = Path();
    for (var i = 0; i < points.length; i++) {
      final x = xForIndex(i);
      final y = yForValue(points[i].total);
      if (i == 0) {
        linePath.moveTo(x, y);
      } else {
        // Smooth curve using quadratic bezier
        final prevX = xForIndex(i - 1);
        final prevY = yForValue(points[i - 1].total);
        final cx = (prevX + x) / 2;
        linePath.quadraticBezierTo(cx, prevY, x, y);
      }
    }

    final fillPath = Path.from(linePath)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    final fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [fillColor, fillColor.withValues(alpha: 0.02)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));

    canvas.drawPath(fillPath, fillPaint);

    final strokePaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(linePath, strokePaint);

    // The point being read, if any: a guide down to the axis so the eye
    // can see where on the line the figure above came from.
    final picked = selected;
    if (picked != null && picked >= 0 && picked < points.length) {
      final x = xForIndex(picked);
      final y = yForValue(points[picked].total);
      canvas.drawLine(
        Offset(x, y),
        Offset(x, size.height),
        Paint()
          ..color = strokeColor.withValues(alpha: 0.45)
          ..strokeWidth = 1.2,
      );
      canvas.drawCircle(
        Offset(x, y),
        9,
        Paint()..color = strokeColor.withValues(alpha: 0.16),
      );
      canvas.drawCircle(Offset(x, y), 4.5, Paint()..color = strokeColor);
      return;
    }

    // Nothing picked: mark the latest, which is what the readout shows.
    final lastX = xForIndex(points.length - 1);
    final lastY = yForValue(points.last.total);
    canvas.drawCircle(Offset(lastX, lastY), 3.5, Paint()..color = strokeColor);
    canvas.drawCircle(
      Offset(lastX, lastY),
      7,
      Paint()..color = strokeColor.withValues(alpha: 0.12),
    );
  }

  @override
  bool shouldRepaint(covariant _TrendPainter oldDelegate) {
    return oldDelegate.points != points ||
        oldDelegate.selected != selected ||
        oldDelegate.strokeColor != strokeColor ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.fillColor != fillColor;
  }
}
