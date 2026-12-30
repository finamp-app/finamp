import 'dart:async';
import 'dart:convert';

import 'package:finamp/models/jellyfin_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';

final _upcomingReleasesLogger = Logger("UpcomingReleases");

/// A release that has been announced but is not out yet.
class UpcomingRelease {
  const UpcomingRelease({
    required this.releaseGroupMbid,
    required this.title,
    required this.releaseDate,
    this.primaryType,
    this.secondaryTypes = const [],
    this.coverBaseUrl,
  });

  final String releaseGroupMbid;
  final String title;
  final DateTime releaseDate;
  final String? primaryType;
  final List<String> secondaryTypes;

  /// Cover Art Archive base URL of the release or release group, without the
  /// `/front-<size>` suffix. The image may 404 if no cover was uploaded yet.
  final String? coverBaseUrl;

  /// Front cover in one of the sizes the Cover Art Archive offers (250, 500, 1200).
  Uri? coverUrl({int size = 250}) => coverBaseUrl == null ? null : Uri.parse("$coverBaseUrl/front-$size");

  /// The moment the release comes out: local midnight of the release date.
  DateTime get releaseMoment => releaseDate;

  /// "Audio drama", "Audiobook" etc. are more telling than the primary type "Other".
  String? get displayType =>
      (primaryType == null || primaryType == "Other") && secondaryTypes.isNotEmpty ? secondaryTypes.first : primaryType;

  Uri get musicBrainzUrl => Uri.parse("https://musicbrainz.org/release-group/$releaseGroupMbid");

  /// Whole days from [now] (local date) until the release date. 0 means today.
  int daysUntil(DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    return releaseDate.difference(today).inDays;
  }
}

/// Collects announced releases for an artist from two sources:
///
/// * ListenBrainz' "fresh releases" feed: one request returns every album,
///   single and EP of the next [lookaheadDays] days for all artists. It is
///   fetched once per [cacheDuration] and filtered per artist locally.
/// * The MusicBrainz release groups of the artist. This also covers types the
///   feed leaves out (audio dramas, audiobooks, other "Other" releases). It is
///   requested per artist, cached for [cacheDuration] and throttled to one
///   request per second as MusicBrainz asks.
class UpcomingReleasesService {
  UpcomingReleasesService({http.Client? client}) : _client = client ?? http.Client();

  static const int lookaheadDays = 90;
  static const Duration cacheDuration = Duration(hours: 12);
  static const int _maxMusicBrainzPages = 5;
  static const int _musicBrainzPageSize = 100;
  static const Duration _musicBrainzMinInterval = Duration(milliseconds: 1100);

  final http.Client _client;
  String? _userAgent;

  // ListenBrainz feed, grouped by artist MBID.
  Map<String, List<UpcomingRelease>>? _feedByArtist;
  DateTime? _feedFetchedAt;
  Future<Map<String, List<UpcomingRelease>>>? _feedInFlight;

  // MusicBrainz, per artist MBID.
  final Map<String, (DateTime, List<UpcomingRelease>)> _musicBrainzCache = {};
  final Map<String, Future<List<UpcomingRelease>>> _musicBrainzInFlight = {};
  Future<void> _musicBrainzQueue = Future.value();
  DateTime _lastMusicBrainzRequest = DateTime.fromMillisecondsSinceEpoch(0);

  Future<List<UpcomingRelease>> getForArtist(String artistMbid) async {
    final mbid = artistMbid.toLowerCase();
    final results = await Future.wait([
      _getFeed().then((feed) => feed[mbid] ?? const <UpcomingRelease>[]).catchError((Object e) {
        _upcomingReleasesLogger.warning("ListenBrainz feed failed: $e");
        return const <UpcomingRelease>[];
      }),
      _getFromMusicBrainz(mbid).catchError((Object e) {
        _upcomingReleasesLogger.warning("MusicBrainz lookup failed: $e");
        return const <UpcomingRelease>[];
      }),
    ]);

    // Merge by release group. The feed comes first, its cover points to a
    // concrete release that is known to have art.
    final merged = <String, UpcomingRelease>{};
    for (final release in results.expand((list) => list)) {
      merged.putIfAbsent(release.releaseGroupMbid, () => release);
    }
    final now = DateTime.now();
    return merged.values.where((release) => release.daysUntil(now) >= 0).toList()
      ..sort((a, b) => a.releaseDate.compareTo(b.releaseDate));
  }

  Future<String> _getUserAgent() async {
    if (_userAgent != null) return _userAgent!;
    final packageInfo = await PackageInfo.fromPlatform();
    // MusicBrainz/ListenBrainz ask clients to identify themselves.
    return _userAgent = "Finamp/${packageInfo.version} ( https://github.com/finamp-app/finamp )";
  }

  // ---------------------------------------------------------------- ListenBrainz

  Future<Map<String, List<UpcomingRelease>>> _getFeed() {
    final fetchedAt = _feedFetchedAt;
    if (_feedByArtist != null && fetchedAt != null && DateTime.now().difference(fetchedAt) < cacheDuration) {
      return Future.value(_feedByArtist);
    }
    return _feedInFlight ??= _fetchFeed().whenComplete(() => _feedInFlight = null);
  }

  Future<Map<String, List<UpcomingRelease>>> _fetchFeed() async {
    final uri = Uri.parse(
      "https://api.listenbrainz.org/1/explore/fresh-releases/",
    ).replace(queryParameters: {"days": "$lookaheadDays", "past": "false", "future": "true"});
    final response = await _client.get(uri, headers: {"User-Agent": await _getUserAgent()});
    if (response.statusCode != 200) {
      throw Exception("ListenBrainz returned HTTP ${response.statusCode}");
    }

    final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    final releases = (json["payload"]?["releases"] as List<dynamic>? ?? const []);

    // Several releases (editions, countries) can belong to one release group:
    // keep only the earliest one per group.
    final byGroup = <String, (UpcomingRelease, List<String>)>{};
    for (final raw in releases.whereType<Map<String, dynamic>>()) {
      final release = _parseFeedEntry(raw);
      if (release == null) continue;
      final artistMbids = (raw["artist_mbids"] as List<dynamic>? ?? const [])
          .whereType<String>()
          .map((id) => id.toLowerCase())
          .toList();
      final existing = byGroup[release.releaseGroupMbid];
      if (existing == null || release.releaseDate.isBefore(existing.$1.releaseDate)) {
        byGroup[release.releaseGroupMbid] = (release, artistMbids);
      }
    }

    final byArtist = <String, List<UpcomingRelease>>{};
    for (final (release, artistMbids) in byGroup.values) {
      for (final artistMbid in artistMbids) {
        (byArtist[artistMbid] ??= []).add(release);
      }
    }

    _upcomingReleasesLogger.info("Loaded ${byGroup.length} upcoming releases from ListenBrainz");
    _feedByArtist = byArtist;
    _feedFetchedAt = DateTime.now();
    return byArtist;
  }

  static UpcomingRelease? _parseFeedEntry(Map<String, dynamic> raw) {
    final groupMbid = raw["release_group_mbid"] as String?;
    final releaseMbid = raw["release_mbid"] as String?;
    final title = raw["release_name"] as String?;
    final date = _parseFullDate(raw["release_date"] as String?);
    if (groupMbid == null || title == null || date == null) return null;
    final secondary = raw["release_group_secondary_type"];
    return UpcomingRelease(
      releaseGroupMbid: groupMbid,
      title: title,
      releaseDate: date,
      primaryType: raw["release_group_primary_type"] as String?,
      secondaryTypes: secondary is String ? [secondary] : const [],
      coverBaseUrl: raw["caa_id"] != null && releaseMbid != null
          ? "https://coverartarchive.org/release/$releaseMbid"
          : null,
    );
  }

  // ------------------------------------------------------------------ MusicBrainz

  Future<List<UpcomingRelease>> _getFromMusicBrainz(String artistMbid) {
    final cached = _musicBrainzCache[artistMbid];
    if (cached != null && DateTime.now().difference(cached.$1) < cacheDuration) {
      return Future.value(cached.$2);
    }
    return _musicBrainzInFlight[artistMbid] ??= _fetchFromMusicBrainz(
      artistMbid,
    ).whenComplete(() => _musicBrainzInFlight.remove(artistMbid));
  }

  Future<List<UpcomingRelease>> _fetchFromMusicBrainz(String artistMbid) async {
    final today = DateTime.now();
    final upcoming = <UpcomingRelease>[];
    var offset = 0;
    for (var page = 0; page < _maxMusicBrainzPages; page++) {
      final json = await _musicBrainzGet(
        Uri.https("musicbrainz.org", "/ws/2/release-group", {
          "artist": artistMbid,
          "fmt": "json",
          "limit": "$_musicBrainzPageSize",
          "offset": "$offset",
        }),
      );
      final groups = (json["release-groups"] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>();
      for (final group in groups) {
        final release = _parseReleaseGroup(group);
        if (release != null && release.daysUntil(today) >= 0) upcoming.add(release);
      }
      final total = json["release-group-count"] as int? ?? 0;
      offset += _musicBrainzPageSize;
      if (offset >= total) break;
    }
    _musicBrainzCache[artistMbid] = (DateTime.now(), upcoming);
    return upcoming;
  }

  /// Runs MusicBrainz requests one after another, at most one per second.
  Future<Map<String, dynamic>> _musicBrainzGet(Uri uri) {
    final completer = Completer<Map<String, dynamic>>();
    _musicBrainzQueue = _musicBrainzQueue.then((_) async {
      final wait = _musicBrainzMinInterval - DateTime.now().difference(_lastMusicBrainzRequest);
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      _lastMusicBrainzRequest = DateTime.now();
      try {
        final response = await _client.get(uri, headers: {"User-Agent": await _getUserAgent()});
        if (response.statusCode != 200) {
          throw Exception("MusicBrainz returned HTTP ${response.statusCode}");
        }
        completer.complete(jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>);
      } catch (e, stackTrace) {
        completer.completeError(e, stackTrace);
      }
    });
    return completer.future;
  }

  static UpcomingRelease? _parseReleaseGroup(Map<String, dynamic> raw) {
    final groupMbid = raw["id"] as String?;
    final title = raw["title"] as String?;
    // Year-only or month-only dates can't be counted down to: skip them.
    final date = _parseFullDate(raw["first-release-date"] as String?);
    if (groupMbid == null || title == null || date == null) return null;
    return UpcomingRelease(
      releaseGroupMbid: groupMbid,
      title: title,
      releaseDate: date,
      primaryType: raw["primary-type"] as String?,
      secondaryTypes: (raw["secondary-types"] as List<dynamic>? ?? const []).whereType<String>().toList(),
      coverBaseUrl: "https://coverartarchive.org/release-group/$groupMbid",
    );
  }

  /// Parses "YYYY-MM-DD" into a local date; null for partial or missing dates.
  static DateTime? _parseFullDate(String? value) {
    if (value == null || value.length != 10) return null;
    final date = DateTime.tryParse(value);
    return date == null ? null : DateTime(date.year, date.month, date.day);
  }
}

final upcomingReleasesServiceProvider = Provider<UpcomingReleasesService>((ref) => UpcomingReleasesService());

/// The MusicBrainz artist ID Jellyfin stored for [artist], if any.
String? musicBrainzArtistId(BaseItemDto artist) {
  final id = artist.providerIds?["MusicBrainzArtist"];
  return (id is String && id.isNotEmpty) ? id : null;
}

/// Upcoming releases for an artist, or an empty list if the artist has no
/// MusicBrainz ID or the request fails (this section is purely optional).
final upcomingReleasesForArtistProvider = FutureProvider.autoDispose.family<List<UpcomingRelease>, String>((
  Ref ref,
  String artistMbid,
) async {
  try {
    return await ref.watch(upcomingReleasesServiceProvider).getForArtist(artistMbid);
  } catch (e) {
    _upcomingReleasesLogger.warning("Could not load upcoming releases: $e");
    return const <UpcomingRelease>[];
  }
});
