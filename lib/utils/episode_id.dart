/// Formal episode identity shared with chainz2 admin: `S{season}E{episode}`.
/// Examples: S1E01, S2E10.
class EpisodeId {
  EpisodeId._();

  static final RegExp formal =
      RegExp(r'^S(\d+)E(\d+)$', caseSensitive: false);
  static final RegExp loose = RegExp(
    r'(?:S(?:eason)?[.\s_-]*)?(\d+)[.\s_-]*(?:E(?:p(?:isode)?)?[.\s_-]*)(\d+)',
    caseSensitive: false,
  );
  /// Compact admin form with no E: S605 → S6E05, S204 → S2E04.
  /// Last two digits are the episode; the rest is the season.
  static final RegExp compact = RegExp(r'^S(\d{3,})$', caseSensitive: false);

  static String format(int season, int episode) {
    final s = season < 1 ? 1 : season;
    final e = episode < 1 ? 1 : episode;
    return 'S${s}E${e.toString().padLeft(2, '0')}';
  }

  /// Parse formal or loose ids. Returns (season, episode) or null.
  static ({int season, int episode})? parse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final t = raw.trim();
    final f = formal.firstMatch(t);
    if (f != null) {
      return (season: int.parse(f.group(1)!), episode: int.parse(f.group(2)!));
    }
    final l = loose.firstMatch(t);
    if (l != null) {
      return (season: int.parse(l.group(1)!), episode: int.parse(l.group(2)!));
    }
    final c = compact.firstMatch(t);
    if (c != null) {
      final digits = c.group(1)!;
      final ep = int.parse(digits.substring(digits.length - 2));
      final season = int.parse(digits.substring(0, digits.length - 2));
      if (season >= 1 && ep >= 1) return (season: season, episode: ep);
    }
    return null;
  }

  static String normalize(String? raw, {int fallbackSeason = 1, int fallbackEp = 1}) {
    final p = parse(raw);
    if (p != null) return format(p.season, p.episode);
    return format(fallbackSeason, fallbackEp);
  }

  static int compare(String a, String b) {
    final pa = parse(a);
    final pb = parse(b);
    if (pa == null && pb == null) return a.compareTo(b);
    if (pa == null) return 1;
    if (pb == null) return -1;
    final c = pa.season.compareTo(pb.season);
    return c != 0 ? c : pa.episode.compareTo(pb.episode);
  }
}
