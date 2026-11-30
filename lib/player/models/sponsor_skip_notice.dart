import '../../videos/models/sponsor_segment_types.dart';

/// Each automatic skip creates a new action, even on a repeated queue entry.
class SponsorSkipNotice {
  final int startMs;
  final int endMs;
  final List<SponsorSegmentType> categories;
  final bool canReplay;
  final DateTime createdAt;

  const SponsorSkipNotice({
    required this.startMs,
    required this.endMs,
    required this.categories,
    required this.canReplay,
    required this.createdAt,
  });
}
