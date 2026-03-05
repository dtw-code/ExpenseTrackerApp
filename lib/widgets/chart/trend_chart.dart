import 'package:flutter/material.dart';

class TrendPoint {
  const TrendPoint({
    required this.date,
    required this.total,
  });

  final DateTime date;
  final double total;
}

class TrendChart extends StatelessWidget {
  const TrendChart({
    super.key,
    required this.points,
    this.height = 180,
    this.label,
  });

  final List<TrendPoint> points;
  final double height;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final effectivePoints =
        points.where((p) => p.total >= 0).toList(growable: false);

    return Container(
      height: height,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          colors: [
            colorScheme.surfaceVariant.withOpacity(0.4),
            colorScheme.surfaceVariant.withOpacity(0.1),
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (label != null) ...[
            Text(
              label!,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: 12),
          ],
          Expanded(
            child: effectivePoints.length < 2
                ? Center(
                    child: Text(
                      'Add more expenses to see a trend',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                    ),
                  )
                : CustomPaint(
                    painter: _TrendPainter(
                      points: effectivePoints,
                      strokeColor: colorScheme.primary,
                      gridColor: colorScheme.onSurfaceVariant.withOpacity(0.18),
                      fillColor: colorScheme.primary.withOpacity(0.18),
                    ),
                    child: const SizedBox.expand(),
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
    required this.strokeColor,
    required this.gridColor,
    required this.fillColor,
  });

  final List<TrendPoint> points;
  final Color strokeColor;
  final Color gridColor;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;

    // Grid
    final gridPaint = Paint()
      ..color = gridColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    const gridLines = 4;
    for (var i = 1; i <= gridLines; i++) {
      final y = size.height * (i / (gridLines + 1));
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final minY = points
        .fold<double>(double.infinity, (m, p) => p.total < m ? p.total : m);
    final maxY = points.fold<double>(
      0,
      (m, p) => p.total > m ? p.total : m,
    );
    final range = (maxY - minY).abs();
    final padding = range == 0 ? (maxY == 0 ? 1.0 : maxY * 0.1) : range * 0.12;
    final low = (minY - padding).clamp(0.0, double.infinity);
    final high = (maxY + padding).clamp(low + 1e-9, double.infinity);

    double normY(double y) {
      return ((y - low) / (high - low)).clamp(0.0, 1.0);
    }

    // Even spacing across available width (prevents vertical-line collapse)
    double xForIndex(int i) {
      final denom = (points.length - 1);
      return denom == 0 ? 0.0 : (i / denom) * size.width;
    }

    double yForValue(double v) {
      final ny = normY(v);
      return size.height - ny * size.height;
    }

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
        colors: [
          fillColor,
          fillColor.withOpacity(0.02),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));

    canvas.drawPath(fillPath, fillPaint);

    final strokePaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(linePath, strokePaint);

    // Last point marker
    final lastX = xForIndex(points.length - 1);
    final lastY = yForValue(points.last.total);
    final dotPaint = Paint()..color = strokeColor;
    canvas.drawCircle(Offset(lastX, lastY), 3.5, dotPaint);
    canvas.drawCircle(
      Offset(lastX, lastY),
      7,
      Paint()..color = strokeColor.withOpacity(0.12),
    );
  }

  @override
  bool shouldRepaint(covariant _TrendPainter oldDelegate) {
    return oldDelegate.points != points ||
        oldDelegate.strokeColor != strokeColor ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.fillColor != fillColor;
  }
}

