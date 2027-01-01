import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:amicons/amicons.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:loading_animation_widget/loading_animation_widget.dart';
import 'package:mrdb/home/navs/first_page/preview_page.dart';
import 'package:mrdb/home/navs/first_page/random_movie_page.dart';
import 'package:mrdb/constens/keys.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mrdb/home/bottom_nav.dart';
import 'package:mrdb/services/app_theme_service.dart';
import 'package:mrdb/services/network_service.dart';
import 'package:mrdb/widgets/network_status_widgets.dart';
import 'package:provider/provider.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shimmer/shimmer.dart';
import '../../../main.dart';
import '../../../provider/favorites_provider.dart';

int pageNum = DateTime.now().second;

class HomePage extends ConsumerStatefulWidget {
  final String? lang;
  const HomePage({super.key, this.lang});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with WidgetsBindingObserver {
  // State variables
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasError = false;
  bool _isSearching = false;
  bool _isSlowConnection = false;
  bool _isShowingCached = false;
  NetworkFailureType _failureType = NetworkFailureType.none;
  String? _errorMessage;
  NetworkFailureType _loadMoreFailureType = NetworkFailureType.none;
  String? _loadMoreErrorMessage;

  // Release Category
  HomeReleaseCategory _releaseCategory = HomeReleaseCategory.nowReleased;

  // Language settings (default is null for 'All')
  String? _selectedLangCode;
  final List<Map<String, dynamic>> _languages = [
    {'code': null, 'name': 'All', 'flag': '🌐'},
    {'code': 'en', 'name': 'English', 'flag': '🇬🇧'},
    {'code': 'ml', 'name': 'Malayalam', 'flag': '🇮🇳'},
    {'code': 'ta', 'name': 'Tamil', 'flag': '🇮🇳'},
    {'code': 'hi', 'name': 'Hindi', 'flag': '🇮🇳'},
    {'code': 'te', 'name': 'Telugu', 'flag': '🇮🇳'},
    {'code': 'kn', 'name': 'Kannada', 'flag': '🇮🇳'},
    {'code': 'ja', 'name': 'Japanese', 'flag': '🇯🇵'},
    {'code': 'ko', 'name': 'Korean', 'flag': '🇰🇷'},
    {'code': 'es', 'name': 'Spanish', 'flag': '🇪🇸'},
    {'code': 'fr', 'name': 'French', 'flag': '🇫🇷'},
    {'code': 'de', 'name': 'German', 'flag': '🇩🇪'},
    {'code': 'pt', 'name': 'Portuguese', 'flag': '🇧🇷'},
  ];

  // Genre settings
  final Set<int> _selectedGenreIds = {};
  final List<Map<String, dynamic>> _genres = [
    {'id': 28, 'name': 'Action', 'icon': Icons.flash_on_rounded},
    {'id': 12, 'name': 'Adventure', 'icon': Icons.explore_rounded},
    {'id': 16, 'name': 'Animation', 'icon': Icons.animation_rounded},
    {
      'id': 35,
      'name': 'Comedy',
      'icon': Icons.sentiment_very_satisfied_rounded,
    },
    {'id': 80, 'name': 'Crime', 'icon': Icons.local_police_rounded},
    {'id': 99, 'name': 'Documentary', 'icon': Icons.menu_book_rounded},
    {'id': 18, 'name': 'Drama', 'icon': Icons.theater_comedy_rounded},
    {'id': 10751, 'name': 'Family', 'icon': Icons.family_restroom_rounded},
    {'id': 14, 'name': 'Fantasy', 'icon': Icons.auto_fix_high_rounded},
    {'id': 27, 'name': 'Horror', 'icon': Icons.nightlight_round},
    {'id': 10402, 'name': 'Music', 'icon': Icons.music_note_rounded},
    {'id': 9648, 'name': 'Mystery', 'icon': Icons.search_rounded},
    {'id': 10749, 'name': 'Romance', 'icon': Icons.favorite_rounded},
    {'id': 878, 'name': 'Sci-Fi', 'icon': Icons.rocket_launch_rounded},
    {'id': 53, 'name': 'Thriller', 'icon': Icons.warning_amber_rounded},
    {'id': 10752, 'name': 'War', 'icon': Icons.military_tech_rounded},
  ];

  // Data
  List<dynamic> _movies = [];
  List<dynamic> _carouselMovies = [];
  bool _isCarouselLoading = false;

  // Controllers
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  final PageController _heroCarouselController = PageController();
  final ValueNotifier<bool> _showScrollToTop = ValueNotifier<bool>(false);
  int _currentHeroPage = 0;
  Timer? _heroTimer;
  Timer? _reconnectTimer;
  bool _isCheckingReconnect = false;
  int _imageRetryEpoch = 0;
  bool _isRouteCurrent = true;
  bool _isAppForeground = true;
  bool _isHomeTabActive = true;

  // Constants
  static const int _maxRetryAttempts = 3;
  static const Duration _retryDelay = Duration(seconds: 1);
  static const double _scrollToTopThreshold = 420;
  static const double _loadMoreThreshold = 150;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _selectedLangCode = widget.lang ?? userDeviceLanguageCode;
    _releaseCategory = ref.read(homeReleaseCategoryProvider);
    _isHomeTabActive = ref.read(currentIndexProvider) == 0;
    _scrollController.addListener(_onScrollPositionChanged);
    _initializeData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (_isRouteCurrent != isCurrent) {
      _isRouteCurrent = isCurrent;
    }
    _syncCarouselAutoPlay();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_isAppForeground != foreground) {
      _isAppForeground = foreground;
      _syncCarouselAutoPlay();
    }
  }

  bool get _shouldAutoPlayCarousel =>
      mounted &&
      _isRouteCurrent &&
      _isAppForeground &&
      _isHomeTabActive &&
      !_isSearching &&
      _carouselMovies.length > 1;

  void _syncCarouselAutoPlay() {
    if (_shouldAutoPlayCarousel) {
      if (_heroTimer == null || !_heroTimer!.isActive) {
        _startHeroAutoSlide();
      }
    } else {
      _heroTimer?.cancel();
      _heroTimer = null;
    }
  }

  void _onScrollPositionChanged() {
    if (!_scrollController.hasClients) return;
    final shouldShow = _scrollController.offset > _scrollToTopThreshold &&
        _movies.isNotEmpty &&
        !_isLoading;
    if (_showScrollToTop.value != shouldShow) {
      _showScrollToTop.value = shouldShow;
    }
  }

  void _startHeroAutoSlide() {
    _heroTimer?.cancel();
    _heroTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_shouldAutoPlayCarousel || !_heroCarouselController.hasClients) {
        _heroTimer?.cancel();
        _heroTimer = null;
        return;
      }
      final count = _carouselMovies.length;
      if (count <= 1) return;
      final nextPage = (_currentHeroPage + 1) % count;
      _heroCarouselController.animateToPage(
        nextPage,
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _heroTimer?.cancel();
    _reconnectTimer?.cancel();
    _heroCarouselController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.removeListener(_onScrollPositionChanged);
    _scrollController.dispose();
    _showScrollToTop.dispose();
    super.dispose();
  }

  void _startAutoReconnectIfNeeded() {
    if (_reconnectTimer?.isActive ?? false) return;
    _reconnectTimer = Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final needsRecover = _isShowingCached ||
          _hasError ||
          _loadMoreFailureType != NetworkFailureType.none;
      if (!needsRecover) {
        timer.cancel();
        return;
      }
      if (_isCheckingReconnect || _isLoading || _isLoadingMore) return;
      _isCheckingReconnect = true;
      try {
        final online = await NetworkService.instance.hasInternet(
          forceRefresh: true,
        );
        if (online && mounted) {
          timer.cancel();
          setState(() {
            _imageRetryEpoch++;
          });
          if (_hasError || _isShowingCached) {
            _retryCurrentAction();
          } else if (_loadMoreFailureType != NetworkFailureType.none) {
            pageNum++;
            _fetchMovies(isLoadMore: true, skipOfflinePrecheck: true);
          }
          if (_carouselMovies.isEmpty) {
            _fetchCarouselMovies();
          }
        }
      } finally {
        _isCheckingReconnect = false;
      }
    });
  }

  Future<void> _initializeData() async {
    await Future.wait([
      _fetchMovies(isInitialLoad: true),
      _fetchCarouselMovies(),
    ]);
  }

  // Core supported languages for multi-language discovery when "All" is active
  static const List<String> _kAllDiscoveryLanguages = [
    'ml',
    'ta',
    'hi',
    'te',
    'en',
    'kn',
    'ko',
    'ja',
  ];

  String get _homeCacheKey =>
      'cached_movies_${_releaseCategory.name}_${_selectedLangCode ?? 'all'}';

  Future<void> _saveCachedMovies(List<dynamic> movies) async {
    if (_isSearching || _selectedGenreIds.isNotEmpty || movies.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final subset = movies.take(30).toList();
      await prefs.setString(_homeCacheKey, jsonEncode(subset));
    } catch (_) {}
  }

  Future<List<dynamic>> _loadCachedMovies() async {
    if (_isSearching || _selectedGenreIds.isNotEmpty) return const [];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_homeCacheKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded;
    } catch (_) {}
    return const [];
  }

  Future<void> _fetchMovies({
    bool isInitialLoad = false,
    bool isRefresh = false,
    bool isLoadMore = false,
    bool skipOfflinePrecheck = false,
  }) async {
    if (isLoadMore && (_isLoadingMore || !mounted)) return;

    setState(() {
      if (isInitialLoad || isRefresh) {
        _isLoading = true;
        _hasError = false;
        _isSlowConnection = false;
        _isShowingCached = false;
        _failureType = NetworkFailureType.none;
        _errorMessage = null;
        _loadMoreFailureType = NetworkFailureType.none;
        _loadMoreErrorMessage = null;
        pageNum = 1;
      }
      if (isLoadMore) {
        _isLoadingMore = true;
        _loadMoreFailureType = NetworkFailureType.none;
        _loadMoreErrorMessage = null;
      }
    });

    // Fast offline check before launching parallel TMDB calls (bypassed on explicit retry)
    if (!skipOfflinePrecheck) {
      final hasInternet = await NetworkService.instance.hasInternet(
        forceRefresh: isRefresh || isLoadMore,
      );
      if (!hasInternet) {
        if (isLoadMore && pageNum > 1) pageNum--;
        await _handleClassifiedFailure(
          const TmdbFetchException(
            type: NetworkFailureType.noInternet,
            message: 'No internet connection. Please check Wi-Fi or mobile data.',
          ),
          isLoadMore: isLoadMore,
        );
        return;
      }
    }

    Object? lastError;

    for (int attempt = 0; attempt < _maxRetryAttempts; attempt++) {
      try {
        List<dynamic> results = [];

        if (_selectedLangCode == null) {
          // "All Languages" active: fetch latest, top-rated movies across all languages in parallel
          final responses = await Future.wait(
            _kAllDiscoveryLanguages.map(
              (lang) => _fetchLanguageBatch(lang, pageNum),
            ),
          );
          results = _blendMultiLanguageMovies(responses);

          // If parallel batches were empty, fallback to generic discover
          if (results.isEmpty) {
            final fallbackUrl = _buildMovieUrl();
            final data = await NetworkService.instance.getTmdbUriJson(
              fallbackUrl,
              timeout: const Duration(seconds: 15),
              maxAttempts: 1,
              onSlowConnection: _markSlowConnection,
            );
            if (data is Map) {
              results = (data['results'] as List<dynamic>? ?? []).where((m) {
                if (m is! Map<String, dynamic>) return false;
                final poster = m['poster_path']?.toString().trim();
                return poster != null &&
                    poster.isNotEmpty &&
                    poster != 'null' &&
                    poster != 'undefined';
              }).toList();
            }
          }
        } else {
          // Single specific language selected
          final url = _buildMovieUrl();
          final data = await NetworkService.instance.getTmdbUriJson(
            url,
            timeout: const Duration(seconds: 15),
            maxAttempts: 1,
            onSlowConnection: _markSlowConnection,
          );

          if (data is Map) {
            results = (data['results'] as List<dynamic>? ?? []).where((m) {
              if (m is! Map<String, dynamic>) return false;
              final poster = m['poster_path']?.toString().trim();
              return poster != null &&
                  poster.isNotEmpty &&
                  poster != 'null' &&
                  poster != 'undefined';
            }).toList();
          }
        }

        if (!mounted) return;

        setState(() {
          if (isLoadMore) {
            final existingIds = _movies.map((m) => m['id']).toSet();
            final uniqueResults = results
                .where((m) => !existingIds.contains(m['id']))
                .toList();
            _movies.addAll(uniqueResults);
          } else {
            final seen = <dynamic>{};
            _movies = results.where((m) => seen.add(m['id'])).toList();
          }
          _isLoading = false;
          _isLoadingMore = false;
          _hasError = false;
          _isSlowConnection = false;
          _isShowingCached = false;
          _failureType = NetworkFailureType.none;
          _errorMessage = null;
        });

        if (!isLoadMore && pageNum == 1) {
          _saveCachedMovies(_movies);
        }
        return;
      } catch (e) {
        lastError = e;
        debugPrint('Movie fetch error (attempt ${attempt + 1}): $e');

        if (e is TmdbFetchException &&
            e.type == NetworkFailureType.noInternet) {
          break;
        }

        if (attempt < _maxRetryAttempts - 1) {
          _markSlowConnection();
          await Future.delayed(_retryDelay);
        }
      }
    }

    if (isLoadMore && pageNum > 1) pageNum--;
    await _handleClassifiedFailure(
      lastError ?? Exception('Failed to load movies'),
      isLoadMore: isLoadMore,
    );
  }

  Future<void> _fetchCarouselMovies() async {
    if (!mounted) return;
    setState(() => _isCarouselLoading = true);

    try {
      final hasInternet = await NetworkService.instance.hasInternet();
      if (!hasInternet) {
        if (mounted) setState(() => _isCarouselLoading = false);
        return;
      }

      final now = DateTime.now();
      final todayDate = DateTime(now.year, now.month, now.day);
      final lang = _selectedLangCode;
      final hasLang = lang != null && lang.isNotEmpty;

      String fmtDate(DateTime d) {
        final m = d.month.toString().padLeft(2, '0');
        final day = d.day.toString().padLeft(2, '0');
        return '${d.year}-$m-$day';
      }

      List<Map<String, dynamic>> filterWindowResults(
        dynamic data, {
        required DateTime start,
        required DateTime end,
        required double minRating,
      }) {
        if (data is! Map) return const [];
        final raw = data['results'] as List<dynamic>? ?? [];
        final valid = <Map<String, dynamic>>[];
        for (final item in raw) {
          if (item is! Map) continue;
          final m = Map<String, dynamic>.from(item);

          final backdrop = m['backdrop_path']?.toString().trim();
          final poster = m['poster_path']?.toString().trim();
          if (backdrop == null ||
              backdrop.isEmpty ||
              backdrop == 'null' ||
              poster == null ||
              poster.isEmpty ||
              poster == 'null') {
            continue;
          }

          final releaseStr = (m['release_date'] ?? '').toString().trim();
          final parsedDate = DateTime.tryParse(releaseStr);
          if (parsedDate == null) continue;
          final releaseDay = DateTime(
            parsedDate.year,
            parsedDate.month,
            parsedDate.day,
          );
          if (releaseDay.isBefore(start) || releaseDay.isAfter(end)) {
            continue;
          }

          final rating = (m['vote_average'] as num?)?.toDouble() ?? 0.0;
          if (rating < minRating) continue;

          valid.add(m);
        }

        valid.sort((a, b) {
          final ratingA = (a['vote_average'] as num?)?.toDouble() ?? 0.0;
          final ratingB = (b['vote_average'] as num?)?.toDouble() ?? 0.0;
          final ratingCmp = ratingB.compareTo(ratingA);
          if (ratingCmp != 0) return ratingCmp;
          final popA = (a['popularity'] as num?)?.toDouble() ?? 0.0;
          final popB = (b['popularity'] as num?)?.toDouble() ?? 0.0;
          return popB.compareTo(popA);
        });
        return valid;
      }

      Future<List<Map<String, dynamic>>> queryWindow({
        required DateTime start,
        required DateTime end,
        String? langCode,
        required double minVote,
        required int minCount,
      }) async {
        final langParam = (langCode != null && langCode.isNotEmpty)
            ? '&with_original_language=$langCode'
            : '';
        final uri = Uri.parse(
          'https://api.themoviedb.org/3/discover/movie'
          '?api_key=${AppConstants.apiKey}'
          '$langParam'
          '&primary_release_date.gte=${fmtDate(start)}'
          '&primary_release_date.lte=${fmtDate(end)}'
          '&vote_average.gte=$minVote'
          '&vote_count.gte=$minCount'
          '&sort_by=vote_average.desc'
          '&page=1',
        );
        final data = await NetworkService.instance.getTmdbUriJson(
          uri,
          timeout: const Duration(seconds: 12),
          maxAttempts: 1,
        );
        return filterWindowResults(
          data,
          start: start,
          end: end,
          minRating: minVote,
        );
      }

      final List<Map<String, dynamic>> collected = [];
      final Set<dynamic> seenIds = {};

      // Start from last month and repeat stepping back month-by-month until we have top rated movies
      for (int monthOffset = 0;
          monthOffset < 12 && collected.length < 5;
          monthOffset++) {
        final windowEnd = todayDate.subtract(Duration(days: monthOffset * 30));
        final windowStart = windowEnd.subtract(const Duration(days: 30));

        var monthMatches = await queryWindow(
          start: windowStart,
          end: windowEnd,
          langCode: lang,
          minVote: hasLang ? 6.0 : 6.5,
          minCount: hasLang ? 5 : 20,
        );

        // If a narrow language has fewer high-vote-count titles in this month, check lower vote count in the SAME month
        if (monthMatches.isEmpty && hasLang) {
          monthMatches = await queryWindow(
            start: windowStart,
            end: windowEnd,
            langCode: lang,
            minVote: 5.8,
            minCount: 2,
          );
        }

        for (final m in monthMatches) {
          if (seenIds.add(m['id'])) {
            collected.add(m);
            if (collected.length >= 5) break;
          }
        }
      }

      // If a narrow language had zero qualifying recent releases across 12 months, fall back to global recent months
      if (collected.isEmpty && hasLang) {
        for (int monthOffset = 0;
            monthOffset < 6 && collected.length < 5;
            monthOffset++) {
          final windowEnd =
              todayDate.subtract(Duration(days: monthOffset * 30));
          final windowStart = windowEnd.subtract(const Duration(days: 30));

          final monthMatches = await queryWindow(
            start: windowStart,
            end: windowEnd,
            langCode: null,
            minVote: 6.5,
            minCount: 20,
          );
          for (final m in monthMatches) {
            if (seenIds.add(m['id'])) {
              collected.add(m);
              if (collected.length >= 5) break;
            }
          }
        }
      }

      if (!mounted) return;
      setState(() {
        _carouselMovies = collected.take(5).toList();
        _currentHeroPage = 0;
        _isCarouselLoading = false;
      });
      if (_heroCarouselController.hasClients) {
        _heroCarouselController.jumpToPage(0);
      }
      _syncCarouselAutoPlay();
    } catch (e) {
      debugPrint('Carousel fetch error: $e');
      if (mounted) setState(() => _isCarouselLoading = false);
    }
  }

  void _markSlowConnection() {
    if (mounted && _isLoading && !_isSlowConnection) {
      setState(() => _isSlowConnection = true);
    }
  }

  Future<List<dynamic>> _fetchLanguageBatch(String langCode, int page) async {
    final url = _buildMovieUrl(lang: langCode, page: page);
    try {
      final data = await NetworkService.instance.getTmdbUriJson(
        url,
        timeout: const Duration(seconds: 12),
        maxAttempts: 1,
        onSlowConnection: _markSlowConnection,
      );
      if (data is Map) {
        return (data['results'] as List<dynamic>? ?? []).where((m) {
          if (m is! Map<String, dynamic>) return false;
          final poster = m['poster_path']?.toString().trim();
          return poster != null &&
              poster.isNotEmpty &&
              poster != 'null' &&
              poster != 'undefined';
        }).toList();
      }
    } catch (e) {
      debugPrint('Error fetching language batch for $langCode: $e');
      if (e is TmdbFetchException && e.type == NetworkFailureType.noInternet) {
        rethrow;
      }
    }
    return [];
  }

  List<dynamic> _blendMultiLanguageMovies(List<List<dynamic>> languageBatches) {
    final List<dynamic> blended = [];
    final Set<dynamic> seenIds = {};
    int maxLen = 0;
    for (final batch in languageBatches) {
      if (batch.length > maxLen) maxLen = batch.length;
    }

    for (int i = 0; i < maxLen; i++) {
      for (final batch in languageBatches) {
        if (i < batch.length) {
          final movie = batch[i];
          if (movie is Map<String, dynamic>) {
            final id = movie['id'];
            if (seenIds.add(id)) {
              blended.add(movie);
            }
          }
        }
      }
    }
    return blended;
  }

  Uri _buildMovieUrl({String? lang, int? page}) {
    final now = DateTime.now();
    final today = now.toIso8601String().split('T').first;
    final nextYear = now.add(const Duration(days: 365)).toIso8601String().split('T').first;
    final twoYearsAgo = now.subtract(const Duration(days: 730)).toIso8601String().split('T').first;

    final targetLang = lang ?? _selectedLangCode;
    final targetPage = page ?? pageNum;

    final langParam = (targetLang != null && targetLang.isNotEmpty)
        ? '&with_original_language=$targetLang'
        : '';
    final genreParam = _selectedGenreIds.isNotEmpty
        ? '&with_genres=${_selectedGenreIds.join(',')}'
        : '';

    String dateParam = '';
    String voteParam = '';

    if (_releaseCategory == HomeReleaseCategory.upcoming) {
      dateParam = '&primary_release_date.gte=$today&primary_release_date.lte=$nextYear';
    } else {
      // Latest releases: ensure recent release window (last 2 years) and genuine ratings
      dateParam = '&primary_release_date.gte=$twoYearsAgo&primary_release_date.lte=$today';
      voteParam = '&vote_count.gte=2';
    }

    final sortParam = _releaseCategory == HomeReleaseCategory.upcoming
        ? '&sort_by=primary_release_date.asc'
        : '&sort_by=popularity.desc';

    return Uri.parse(
      'https://api.themoviedb.org/3/discover/movie'
      '?api_key=${AppConstants.apiKey}'
      '$langParam'
      '$genreParam'
      '$dateParam'
      '$voteParam'
      '$sortParam'
      '&page=$targetPage',
    );
  }

  Future<void> _handleClassifiedFailure(
    Object error, {
    required bool isLoadMore,
  }) async {
    final classified = await NetworkService.instance.classifyError(error);
    if (!mounted) return;

    if (!isLoadMore && _movies.isEmpty) {
      final cached = await _loadCachedMovies();
      if (!mounted) return;
      if (cached.isNotEmpty) {
        setState(() {
          _movies = cached;
          _isLoading = false;
          _isLoadingMore = false;
          _isSlowConnection = false;
          _isShowingCached = true;
          _hasError = false;
          _failureType = classified.type;
          _errorMessage = classified.message;
        });
        _startAutoReconnectIfNeeded();
        return;
      }
    }

    final wasLoadMore = _isLoadingMore || isLoadMore;
    setState(() {
      _isLoading = false;
      _isLoadingMore = false;
      _isSlowConnection = false;
      if (wasLoadMore && _movies.isNotEmpty) {
        _loadMoreFailureType = classified.type;
        _loadMoreErrorMessage = classified.message;
      } else {
        _failureType = classified.type;
        _errorMessage = classified.message;
        _hasError = _movies.isEmpty;
      }
    });
    _startAutoReconnectIfNeeded();

    if (!wasLoadMore && _movies.isNotEmpty) {
      _showMessage(classified.message);
    }
  }

  void _retryCurrentAction() {
    if (_isSearching && _searchController.text.trim().isNotEmpty) {
      _searchMovies(_searchController.text);
    } else {
      _fetchMovies(isRefresh: true, skipOfflinePrecheck: true);
    }
  }

  Future<void> _searchMovies(String query) async {
    final trimmedQuery = query.trim();

    if (trimmedQuery.isEmpty) {
      _onRefresh();
      return;
    }

    if (!mounted) return;
    _showScrollToTop.value = false;
    setState(() {
      _isLoading = true;
      _hasError = false;
      _isSlowConnection = false;
      _isShowingCached = false;
      _failureType = NetworkFailureType.none;
      _errorMessage = null;
      _isSearching = true;
    });
    _syncCarouselAutoPlay();

    final isUpcomingSearch = _releaseCategory == HomeReleaseCategory.upcoming;
    final url = Uri.parse(
      isUpcomingSearch
          ? 'https://api.themoviedb.org/3/search/movie'
              '?api_key=${AppConstants.apiKey}'
              '&query=${Uri.encodeComponent(trimmedQuery)}'
          : 'https://api.themoviedb.org/3/search/multi'
              '?api_key=${AppConstants.apiKey}'
              '&query=${Uri.encodeComponent(trimmedQuery)}',
    );

    try {
      final data = await NetworkService.instance.getTmdbUriJson(
        url,
        timeout: const Duration(seconds: 15),
        maxAttempts: 2,
        onSlowConnection: _markSlowConnection,
      );
      if (!mounted) return;
      List<dynamic> results =
          (data is Map ? data['results'] : null) as List<dynamic>? ?? [];
      if (!isUpcomingSearch) {
        results = results.where((item) {
          if (item is! Map) return false;
          final mt = item['media_type']?.toString().toLowerCase() ?? 'movie';
          return mt == 'movie' || mt == 'tv';
        }).toList();
      }
      if (_releaseCategory == HomeReleaseCategory.upcoming) {
        final now = DateTime.now();
        final todayStart = DateTime(now.year, now.month, now.day);
        results = results.where((item) {
          if (item is! Map) return false;
          final rawDate = (item['release_date'] ?? '').toString().trim();
          final parsed = DateTime.tryParse(rawDate);
          if (parsed == null) return false;
          return !parsed.isBefore(todayStart);
        }).toList()
          ..sort((a, b) {
            final da = DateTime.tryParse((a['release_date'] ?? '').toString());
            final db = DateTime.tryParse((b['release_date'] ?? '').toString());
            if (da == null && db == null) return 0;
            if (da == null) return 1;
            if (db == null) return -1;
            return da.compareTo(db);
          });
      }
      setState(() {
        _movies = results;
        pageNum = 1;
        _isLoading = false;
        _isSlowConnection = false;
        _hasError = false;
        _scrollToTop(animate: false);
      });
    } catch (e) {
      final classified = await NetworkService.instance.classifyError(e);
      if (!mounted) return;
      setState(() {
        _movies = [];
        _isLoading = false;
        _isSlowConnection = false;
        _hasError = true;
        _failureType = classified.type;
        _errorMessage = classified.message;
      });
    }
  }



  // ==================== UI LOGIC ====================

  void _onLanguageChange(String? code) {
    if (_selectedLangCode == code) return;
    setState(() {
      _selectedLangCode = code;
      _movies.clear();
      _isSearching = false;
      _searchController.clear();
    });
    userDeviceLanguageCode = code;
    SharedPreferences.getInstance().then((prefs) {
      prefs.setBool('user_manual_selection', true);
      if (code != null) {
        prefs.setString('selected_language', code);
        prefs.setBool('selected_language_cleared', false);
      } else {
        prefs.remove('selected_language');
        prefs.setBool('selected_language_cleared', true);
      }
    });
    _fetchMovies(isInitialLoad: true);
    _fetchCarouselMovies();
  }

  void _toggleGenre(int genreId) {
    setState(() {
      if (_selectedGenreIds.contains(genreId)) {
        _selectedGenreIds.remove(genreId);
      } else {
        _selectedGenreIds.add(genreId);
      }
      _movies.clear();
      _isSearching = false;
      _searchController.clear();
    });
    _fetchMovies(isInitialLoad: true);
  }

  void _clearGenres() {
    if (_selectedGenreIds.isEmpty) return;
    setState(() {
      _selectedGenreIds.clear();
      _movies.clear();
      _isSearching = false;
      _searchController.clear();
    });
    _fetchMovies(isInitialLoad: true);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    showScaffoldMsg(context, txt: message);
  }

  void _scrollToTop({bool animate = true}) {
    if (!_scrollController.hasClients) return;
    if (animate) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 500),
        curve: Curves.fastEaseInToSlowEaseOut,
      );
    } else {
      _scrollController.jumpTo(0);
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    final isNearBottom =
        notification.metrics.pixels >=
        notification.metrics.maxScrollExtent - _loadMoreThreshold;
    if (isNearBottom &&
        !_isLoadingMore &&
        !_isLoading &&
        !_isSearching &&
        _movies.isNotEmpty &&
        _loadMoreFailureType == NetworkFailureType.none) {
      pageNum++;
      _fetchMovies(isLoadMore: true);
    }
    return true;
  }

  Future<void> _onRefresh() async {
    if (_isSearching && _searchController.text.trim().isNotEmpty) {
      await _searchMovies(_searchController.text);
      return;
    }
    setState(() {
      _isSearching = false;
      _searchController.clear();
    });
    _syncCarouselAutoPlay();
    await Future.wait([
      _fetchMovies(isRefresh: true),
      _fetchCarouselMovies(),
    ]);
    _scrollToTop(animate: false);
  }

  bool tap = false;

  @override
  Widget build(BuildContext context) {
    final favProvider = p.Provider.of<FavoritesProvider>(context);
    ref.listen<int>(currentIndexProvider, (prev, next) {
      final isHome = next == 0;
      if (_isHomeTabActive != isHome) {
        _isHomeTabActive = isHome;
        _syncCarouselAutoPlay();
      }
    });
    ref.listen<HomeReleaseCategory>(homeReleaseCategoryProvider, (prev, next) {
      if (prev != next) {
        setState(() {
          _releaseCategory = next;
          _movies.clear();
          _isSearching = false;
          _searchController.clear();
        });
        _syncCarouselAutoPlay();
        _fetchMovies(isInitialLoad: true);
        _scrollToTop(animate: true);
      }
    });

    final palette = AppPalette.of(context);
    final isUpcomingCat = _releaseCategory == HomeReleaseCategory.upcoming;

    return PopScope(
      canPop: tap,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;

        if (_searchFocusNode.hasFocus ||
            _isSearching ||
            _searchController.text.isNotEmpty) {
          final wasSearching = _isSearching;
          _searchFocusNode.unfocus();
          FocusScope.of(context).unfocus();
          _searchController.clear();
          if (wasSearching) {
            setState(() => _isSearching = false);
            await _onRefresh();
          } else {
            setState(() {});
          }
          return;
        }

        if (_releaseCategory == HomeReleaseCategory.upcoming) {
          ref.read(homeReleaseCategoryProvider.notifier).state =
              HomeReleaseCategory.nowReleased;
          return;
        }

        if (!tap) {
          Fluttertoast.showToast(
            msg: 'Press back again to exit',
            toastLength: Toast.LENGTH_SHORT,
            gravity: ToastGravity.BOTTOM,
          );
        }
        setState(() {
          tap = true;
        });
        await Future.delayed(const Duration(seconds: 2));
        if (!mounted) return;
        setState(() {
          tap = false;
        });
      },
      child: Scaffold(
        backgroundColor: palette.bg,
        floatingActionButton: null,
        appBar: AppBar(
          backgroundColor: palette.bg,
          elevation: 0,
          scrolledUnderElevation: 0,
          automaticallyImplyLeading: false,
          toolbarHeight: 58,
          titleSpacing: wt * 0.04,
          title: _buildHomeAppBar(palette, isUpcomingCat),
        ),
        body: Stack(
                children: [
                  NotificationListener<ScrollNotification>(
                    onNotification: _handleScrollNotification,
                    child: RefreshIndicator(
                      onRefresh: _onRefresh,
                      color: palette.accent,
                      backgroundColor: palette.surface,
                      child: CustomScrollView(
                        controller: _scrollController,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          // 1. Search Bar
                          SliverToBoxAdapter(child: _buildSearchBar()),

                          // 1a. Slow Internet / Offline Cache Banner
                          if (_isSlowConnection && _isLoading)
                            const SliverToBoxAdapter(
                              child: NetworkStatusBanner(
                                isSlow: true,
                                message:
                                    'Slow connection detected — still loading movies...',
                              ),
                            )
                          else if (_isShowingCached && !_isLoading)
                            SliverToBoxAdapter(
                              child: NetworkStatusBanner(
                                isOffline: _failureType ==
                                    NetworkFailureType.noInternet,
                                isSlow: _failureType ==
                                    NetworkFailureType.slowOrTimeout,
                                message: _failureType ==
                                        NetworkFailureType.noInternet
                                    ? 'No internet — showing saved movies'
                                    : 'Slow connection — showing saved movies',
                                onRetry: _retryCurrentAction,
                              ),
                            ),

                          // 1b. Trending Hero Carousel (last month, better rated)
                          if (!_isSearching && !(_hasError && _movies.isEmpty))
                            SliverToBoxAdapter(
                              child: _carouselMovies.isNotEmpty
                                  ? _buildTrendingHeroCarousel()
                                  : ((_isCarouselLoading || _isLoading)
                                      ? _buildHeroCarouselShimmer()
                                      : const SizedBox.shrink()),
                            ),

                          // 2. Section Header with Language and Genre filter badges
                          SliverToBoxAdapter(child: _buildSectionHeader()),

                          // 4. Grid View / Loading / Offline / Empty State
                          _isLoading
                              ? SliverToBoxAdapter(child: _buildShimmerLoading())
                              : (_hasError && _movies.isEmpty
                                  ? SliverFillRemaining(
                                      hasScrollBody: false,
                                      child: NetworkStateView(
                                        failureType: _failureType,
                                        customMessage: _errorMessage,
                                        onRetry: _retryCurrentAction,
                                      ),
                                    )
                                  : (_movies.isEmpty
                                      ? SliverToBoxAdapter(
                                          child: _buildEmptyState(),
                                        )
                                      : SliverPadding(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: wt * 0.04,
                                        ),
                                        sliver: SliverGrid(
                                          gridDelegate:
                                              SliverGridDelegateWithFixedCrossAxisCount(
                                                crossAxisCount: 2,
                                                mainAxisSpacing: wt * 0.036,
                                                crossAxisSpacing: wt * 0.034,
                                                mainAxisExtent: wt * 0.80,
                                              ),
                                          delegate: SliverChildBuilderDelegate((
                                            context,
                                            index,
                                          ) {
                                            final movie = _movies[index]
                                                as Map<String, dynamic>;
                                            final genres = _getMovieGenres(movie);
                                            final subtitle =
                                                _getMovieSubtitle(movie, genres);

                                            return _MovieCard(
                                              movie: movie,
                                              genres: genres,
                                              subtitle: subtitle,
                                              imageRetryEpoch: _imageRetryEpoch,
                                              isLiked:
                                                  favProvider.isLiked(movie['id']),
                                              isLiking: favProvider.isMovieLoading(
                                                movie['id'],
                                              ),
                                              onTap: () =>
                                                  _navigateToPreview(movie),
                                                onFavorite: () async {
                                                  try {
                                                    await favProvider.toggleFavorite(
                                                      movieId: movie['id'],
                                                      title: movie['title'] ??
                                                          movie['name'] ??
                                                          '',
                                                      posterPath:
                                                          movie['poster_path'],
                                                      backdropPath:
                                                          movie['backdrop_path'],
                                                      releaseDate:
                                                          movie['release_date'] ??
                                                          movie['first_air_date'],
                                                      rating:
                                                          (movie['vote_average'] ??
                                                                  0)
                                                              .toDouble(),
                                                    );
                                                  } catch (_) {
                                                    _showMessage(
                                                      'Could not update favorite. Check your internet connection.',
                                                    );
                                                  }
                                                },
                                              );
                                            }, childCount: _movies.length),
                                          ),
                                        ))),

                          // 6. Pagination Loader / Offline Footer
                          if (_isLoadingMore)
                            SliverToBoxAdapter(child: _buildLoadingMoreIndicator())
                          else if (_loadMoreFailureType !=
                              NetworkFailureType.none)
                            SliverToBoxAdapter(
                              child: _buildLoadMoreErrorFooter(),
                            ),

                          // Bottom padding
                          SliverToBoxAdapter(child: SizedBox(height: ht * 0.12)),
                        ],
                      ),
                    ),
                  ),

                  // Floating Scroll-To-Top button
                  Positioned(
                    right: 16,
                    bottom: 102,
                    child: _buildScrollToTopButton(),
                  ),
                ],
              ),
      ),
    );
  }

  // ── Simple Friendly Brand AppBar ───────────────────────────────────────────
  Widget _buildHomeAppBar(AppPalette palette, bool isUpcomingCat) {
    final activeAccent = isUpcomingCat ? palette.upcomingAccent : palette.accent;
    final activeInk = isUpcomingCat ? palette.upcomingAccent : palette.accentInk;

    return Padding(
      padding: EdgeInsets.only(right: wt * 0.04),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () {
                HapticFeedback.selectionClick();
                _scrollToTop(animate: true);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: activeAccent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.local_movies_rounded,
                        color: Colors.black,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Flexible(
                      child: RichText(
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        text: TextSpan(
                          children: [
                            TextSpan(
                              text: 'MR',
                              style: TextStyle(
                                color: palette.textPrimary,
                                fontSize: 21,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.2,
                              ),
                            ),
                            TextSpan(
                              text: 'Db',
                              style: TextStyle(
                                color: activeInk,
                                fontSize: 21,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Tooltip(
            message: 'Surprise Me',
            child: Material(
              color: palette.surfaceElevated,
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: _pickSurpriseMovie,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7.5,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.auto_awesome_rounded,
                        color: palette.accentInk,
                        size: 15,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Surprise',
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Modern Floating Scroll-To-Top Button ───────────────────────────────────
  Widget _buildScrollToTopButton() {
    final palette = AppPalette.of(context);
    final bool isUpcoming = _releaseCategory == HomeReleaseCategory.upcoming;
    final Color themeAccent =
        isUpcoming ? palette.upcomingAccent : palette.accent;

    return ValueListenableBuilder<bool>(
      valueListenable: _showScrollToTop,
      builder: (context, visible, _) {
        return IgnorePointer(
          ignoring: !visible,
          child: AnimatedSlide(
            offset: visible ? Offset.zero : const Offset(0, 0.35),
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: AnimatedOpacity(
              opacity: visible ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              child: Tooltip(
                message: 'Back to top',
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () {
                      HapticFeedback.lightImpact();
                      _showScrollToTop.value = false;
                      _scrollToTop(animate: true);
                    },
                    borderRadius: BorderRadius.circular(23),
                    child: Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: palette.navBg.withValues(alpha: 0.96),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: themeAccent.withValues(alpha: 0.45),
                          width: 1.2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: palette.isLight ? 0.14 : 0.55,
                            ),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                          BoxShadow(
                            color: themeAccent.withValues(alpha: 0.14),
                            blurRadius: 14,
                          ),
                        ],
                      ),
                      child: Icon(
                        Icons.arrow_upward_rounded,
                        color: themeAccent,
                        size: 22,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Search Bar ─────────────────────────────────────────────────────────────
  Widget _buildSearchBar() {
    final palette = AppPalette.of(context);
    final bool isUpcoming = _releaseCategory == HomeReleaseCategory.upcoming;
    final Color themeAccent =
        isUpcoming ? palette.upcomingAccent : palette.accent;

    return Padding(
      padding: EdgeInsets.fromLTRB(wt * 0.04, 2, wt * 0.04, 10),
      child: Container(
        decoration: BoxDecoration(
          color: palette.surfaceElevated,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: _isSearching
                ? themeAccent.withValues(alpha: 0.75)
                : palette.border,
            width: 1,
          ),
        ),
        child: TextFormField(
          controller: _searchController,
          focusNode: _searchFocusNode,
          textInputAction: TextInputAction.search,
          onFieldSubmitted: _searchMovies,
          onChanged: (_) => setState(() {}),
          cursorColor: themeAccent,
          cursorHeight: ht * 0.022,
          style: TextStyle(
            color: palette.textPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
          decoration: InputDecoration(
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 11.5,
            ),
            hintText: isUpcoming ? 'Search upcoming...' : 'Search movies...',
            hintStyle: TextStyle(
              color: palette.textMuted,
              fontWeight: FontWeight.w500,
              fontSize: 14,
            ),
            prefixIcon: Icon(
              Icons.search_rounded,
              color: _isSearching
                  ? (isUpcoming ? palette.upcomingAccent : palette.accentInk)
                  : palette.textMuted,
              size: 20,
            ),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 42,
              minHeight: 40,
            ),
            suffixIcon: _searchController.text.isNotEmpty
                ? Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GestureDetector(
                          onTap: () {
                            HapticFeedback.lightImpact();
                            _searchController.clear();
                            setState(() {});
                            _onRefresh();
                          },
                          child: Container(
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              color: palette.surface,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.close_rounded,
                              color: palette.textSecondary,
                              size: 14,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () {
                            HapticFeedback.mediumImpact();
                            _searchMovies(_searchController.text);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: themeAccent,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.arrow_forward_rounded,
                              color: isUpcoming
                                  ? Colors.black
                                  : palette.accentForeground,
                              size: 15,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }

  // ── Friendly Section Header + Quick Filter Strip ──────────────────────────
  Widget _buildSectionHeader() {
    final palette = AppPalette.of(context);
    final isUpcoming = _releaseCategory == HomeReleaseCategory.upcoming;
    final currentLang = _languages.firstWhere(
      (l) => l['code'] == _selectedLangCode,
      orElse: () => _languages.first,
    );
    final quickGenres = _genres.take(6).toList();
    final hasAnyFilter =
        _selectedLangCode != null || _selectedGenreIds.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: wt * 0.04),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 18,
                  decoration: BoxDecoration(
                    color: isUpcoming ? palette.upcomingAccent : palette.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _isSearching
                        ? 'Search Results'
                        : (isUpcoming ? 'Coming Soon' : 'Discover Movies'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (!_isSearching) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 36,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: wt * 0.04),
                children: [
                  _buildFilterPill(
                    palette: palette,
                    selected: _selectedLangCode != null,
                    leading: Text(
                      currentLang['flag'] as String? ?? '🌐',
                      style: const TextStyle(fontSize: 13),
                    ),
                    label: _selectedLangCode != null
                        ? (currentLang['name'] as String)
                        : 'Language',
                    trailingIcon: Icons.keyboard_arrow_down_rounded,
                    onTap: _showLanguageBottomSheet,
                  ),
                  const SizedBox(width: 8),
                  _buildFilterPill(
                    palette: palette,
                    selected: _selectedGenreIds.isNotEmpty,
                    leading: Icon(
                      Icons.tune_rounded,
                      size: 14,
                      color: _selectedGenreIds.isNotEmpty
                          ? palette.accentForeground
                          : palette.textSecondary,
                    ),
                    label: _selectedGenreIds.isEmpty
                        ? 'All Genres'
                        : 'Genres (${_selectedGenreIds.length})',
                    onTap: _showGenreBottomSheet,
                  ),
                  const SizedBox(width: 8),
                  for (final genre in quickGenres) ...[
                    _buildFilterPill(
                      palette: palette,
                      selected: _selectedGenreIds.contains(genre['id']),
                      label: genre['name'] as String,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        _toggleGenre(genre['id'] as int);
                      },
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (hasAnyFilter)
                    _buildFilterPill(
                      palette: palette,
                      selected: false,
                      leading: Icon(
                        Icons.close_rounded,
                        size: 14,
                        color: palette.danger,
                      ),
                      label: 'Reset',
                      labelColor: palette.danger,
                      onTap: () {
                        HapticFeedback.lightImpact();
                        setState(() {
                          _selectedGenreIds.clear();
                          _movies.clear();
                        });
                        if (_selectedLangCode != null) {
                          _onLanguageChange(null);
                        } else {
                          _fetchMovies(isInitialLoad: true);
                        }
                      },
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFilterPill({
    required AppPalette palette,
    required bool selected,
    required String label,
    required VoidCallback onTap,
    Widget? leading,
    IconData? trailingIcon,
    Color? labelColor,
  }) {
    final fg = selected
        ? palette.accentForeground
        : (labelColor ?? palette.textPrimary);
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? palette.accent : palette.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? palette.accent : palette.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null) ...[
              leading,
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
            if (trailingIcon != null) ...[
              const SizedBox(width: 2),
              Icon(trailingIcon, size: 15, color: fg),
            ],
          ],
        ),
      ),
    );
  }

  void _pickSurpriseMovie() {
    HapticFeedback.lightImpact();

    String? tempLang = _selectedLangCode;
    final Set<int> tempGenres = Set<int>.from(_selectedGenreIds);
    double tempMinRating = 6.0;
    bool isSpinning = false;

    String? activeMood;

    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Random Movie Filter',
      barrierColor: Colors.black.withValues(alpha: 0.78),
      transitionDuration: const Duration(milliseconds: 240),
      transitionBuilder: (_, anim, _, child) {
        final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutBack);
        return FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.92, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
      pageBuilder: (ctx, _, _) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            Future<void> launchRoulette({bool skipFilters = false}) async {
              if (isSpinning) return;
              setSheetState(() => isSpinning = true);
              HapticFeedback.heavyImpact();

              final useLang = skipFilters ? null : tempLang;
              final useGenres = skipFilters ? <int>{} : tempGenres;
              final useMinRating = skipFilters ? 0.0 : tempMinRating;

              List<Map<String, dynamic>> pool = [];

              // Try fetching fresh filtered candidates from TMDB if online
              if (await NetworkService.instance.hasInternet()) {
                try {
                  final randomPage = Random().nextInt(4) + 1;
                  final now = DateTime.now();
                  final today = now.toIso8601String().split('T').first;
                  final twoYearsAgo = now
                      .subtract(const Duration(days: 730))
                      .toIso8601String()
                      .split('T')
                      .first;
                  final nextYear = now
                      .add(const Duration(days: 365))
                      .toIso8601String()
                      .split('T')
                      .first;

                  final langQ = (useLang != null && useLang.isNotEmpty)
                      ? '&with_original_language=$useLang'
                      : '';
                  final genreQ = useGenres.isNotEmpty
                      ? '&with_genres=${useGenres.join(',')}'
                      : '';
                  final dateQ =
                      _releaseCategory == HomeReleaseCategory.upcoming
                          ? '&primary_release_date.gte=$today&primary_release_date.lte=$nextYear'
                          : '&primary_release_date.gte=$twoYearsAgo&primary_release_date.lte=$today';
                  final voteQ = useMinRating > 0
                      ? '&vote_average.gte=$useMinRating&vote_count.gte=5'
                      : '';

                  final res = await NetworkService.instance.getTmdbJson(
                    '/3/discover/movie?api_key=${AppConstants.apiKey}$langQ$genreQ$dateQ$voteQ&sort_by=popularity.desc&page=$randomPage',
                    timeout: const Duration(seconds: 8),
                    maxAttempts: 1,
                  );
                  if (res is Map && res['results'] is List) {
                    pool = (res['results'] as List)
                        .whereType<Map>()
                        .map((e) => Map<String, dynamic>.from(e))
                        .where((m) {
                      final poster = m['poster_path']?.toString().trim();
                      return poster != null &&
                          poster.isNotEmpty &&
                          poster != 'null';
                    }).toList();
                  }
                } catch (_) {}
              }

              // Fallback to local loaded movies filtered by criteria
              if (pool.isEmpty) {
                pool = _movies
                    .whereType<Map>()
                    .map((e) => Map<String, dynamic>.from(e))
                    .where((m) {
                  final poster = m['poster_path']?.toString().trim();
                  if (poster == null || poster.isEmpty || poster == 'null') {
                    return false;
                  }
                  if (useLang != null &&
                      (m['original_language']?.toString() ?? '') != useLang) {
                    return false;
                  }
                  if (useGenres.isNotEmpty) {
                    final ids = (m['genre_ids'] as List? ?? []).toSet();
                    if (!useGenres.any(ids.contains)) return false;
                  }
                  final vote = (m['vote_average'] is num)
                      ? (m['vote_average'] as num).toDouble()
                      : 0.0;
                  return vote >= useMinRating;
                }).toList();
              }

              // Final fallback to any movie with a poster
              if (pool.isEmpty) {
                pool = _movies
                    .whereType<Map>()
                    .map((e) => Map<String, dynamic>.from(e))
                    .where((m) {
                  final poster = m['poster_path']?.toString().trim();
                  return poster != null &&
                      poster.isNotEmpty &&
                      poster != 'null';
                }).toList();
              }

              if (!mounted) return;
              if (ctx.mounted) Navigator.pop(ctx);

              if (pool.isEmpty) {
                _showMessage('No movies available to pick from right now.');
                return;
              }

              final pickedMovie = pool[Random().nextInt(pool.length)];
              final genres = _getMovieGenres(pickedMovie);
              final subtitle = _getMovieSubtitle(pickedMovie, genres);

              Navigator.push(
                context,
                PageRouteBuilder(
                  transitionDuration: const Duration(milliseconds: 320),
                  pageBuilder: (context, animation, secondaryAnimation) {
                    return RandomMoviePickerPage(
                      pickedMovie: pickedMovie,
                      subtitle: subtitle,
                      candidateMovies: pool,
                    );
                  },
                  transitionsBuilder:
                      (context, animation, secondaryAnimation, child) {
                    return FadeTransition(opacity: animation, child: child);
                  },
                ),
              );
            }

            final palette = AppPalette.of(sheetCtx);
            final gold = palette.isLight
                ? const Color(0xFFD97706)
                : const Color(0xFFF5C451);
            return Center(
              child: Material(
                color: Colors.transparent,
                child: Container(
                  width: MediaQuery.sizeOf(ctx).width * 0.9,
                  constraints: BoxConstraints(
                    maxWidth: 420,
                    maxHeight: MediaQuery.sizeOf(ctx).height * 0.84,
                  ),
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: palette.border),
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: gold.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    color: gold,
                                    size: 13,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    'SURPRISE PICK',
                                    style: TextStyle(
                                      color: gold,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            if (tempLang != null ||
                                tempGenres.isNotEmpty ||
                                tempMinRating != 0.0 ||
                                activeMood != null)
                              TextButton(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () {
                                  setSheetState(() {
                                    activeMood = null;
                                    tempLang = null;
                                    tempGenres.clear();
                                    tempMinRating = 0.0;
                                  });
                                },
                                child: Text(
                                  'Reset',
                                  style: TextStyle(
                                    color: palette.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            const SizedBox(width: 4),
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              icon: Icon(
                                Icons.close_rounded,
                                color: palette.textSecondary,
                                size: 20,
                              ),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Pick Your Mood',
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Tap a quick mood, customize filters, or skip straight to a pick.',
                          style: TextStyle(
                            color: palette.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          height: 34,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            children: [
                              for (final preset in const [
                                ('Top Rated', 8.0, <int>[]),
                                ('Action', 6.0, [28]),
                                ('Comedy', 6.0, [35]),
                                ('Thriller', 6.0, [53]),
                                ('Horror', 6.0, [27]),
                              ])
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(18),
                                    onTap: () {
                                      HapticFeedback.selectionClick();
                                      setSheetState(() {
                                        activeMood = preset.$1;
                                        tempMinRating = preset.$2;
                                        tempGenres
                                          ..clear()
                                          ..addAll(preset.$3);
                                      });
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: activeMood == preset.$1
                                            ? palette.accent
                                            : palette.surfaceElevated,
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(
                                          color: activeMood == preset.$1
                                              ? palette.accent
                                              : palette.border,
                                        ),
                                      ),
                                      child: Text(
                                        preset.$1,
                                        style: TextStyle(
                                          color: activeMood == preset.$1
                                              ? palette.accentForeground
                                              : palette.textSecondary,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                      Text(
                        'Language',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 36,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: _languages.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (_, idx) {
                            final lang = _languages[idx];
                            final code = lang['code'] as String?;
                            final selected = tempLang == code;
                            return InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setSheetState(() => tempLang = code);
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? gold.withValues(alpha: 0.16)
                                      : palette.surfaceElevated,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: selected ? gold : palette.border,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(lang['flag'] as String? ?? '🌐'),
                                    const SizedBox(width: 5),
                                    Text(
                                      lang['name'] as String,
                                      style: TextStyle(
                                        color: selected
                                            ? gold
                                            : palette.textSecondary,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: isSpinning
                                  ? null
                                  : () => launchRoulette(skipFilters: true),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: palette.textPrimary,
                                elevation: 0,
                                shadowColor: Colors.transparent,
                                side: BorderSide(color: palette.border),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 13),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(13),
                                ),
                              ),
                              child: const Text(
                                'Skip & Pick',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 2,
                            child: ElevatedButton.icon(
                              onPressed: isSpinning ? null : launchRoulette,
                              icon: isSpinning
                                  ? SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: palette.isLight
                                            ? Colors.white
                                            : Colors.black,
                                      ),
                                    )
                                  : const Icon(Icons.casino_rounded, size: 18),
                              label: Text(
                                isSpinning ? 'Picking...' : 'Pick Movie',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                ),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: gold,
                                foregroundColor: palette.isLight
                                    ? Colors.white
                                    : Colors.black,
                                elevation: 0,
                                shadowColor: Colors.transparent,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 13),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(13),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTrendingHeroCarousel() {
    final palette = AppPalette.of(context);
    final heroMovies = _carouselMovies
        .where((m) =>
            m is Map &&
            m['backdrop_path'] != null &&
            m['backdrop_path'].toString().isNotEmpty)
        .take(5)
        .toList();

    if (heroMovies.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.fromLTRB(
        wt * 0.04,
        wt * 0.01,
        wt * 0.04,
        wt * 0.03,
      ),
      child: Column(
        children: [
          SizedBox(
            height: wt * 0.48,
            child: PageView.builder(
              controller: _heroCarouselController,
              itemCount: heroMovies.length,
              onPageChanged: (idx) {
                setState(() => _currentHeroPage = idx);
              },
              itemBuilder: (context, index) {
                final movie = Map<String, dynamic>.from(
                  heroMovies[index] as Map,
                );
                final movieId = movie['id'];
                final title =
                    (movie['title'] ?? movie['name'] ?? 'Movie').toString();
                final backdrop = movie['backdrop_path']?.toString() ?? '';
                final poster = movie['poster_path']?.toString();
                final rating = (movie['vote_average'] ?? 0.0);
                final ratingStr =
                    rating is num ? rating.toStringAsFixed(1) : rating.toString();
                final genres = _getMovieGenres(movie);
                final subtitle = _getMovieSubtitle(movie, genres);
                final heroTag = 'hero_carousel_$movieId';
                final titleHeroTag = 'hero_carousel_title_$movieId';

                return InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: () {
                    HapticFeedback.lightImpact();
                    Navigator.push(
                      context,
                      PageRouteBuilder(
                        transitionDuration: const Duration(milliseconds: 380),
                        reverseTransitionDuration: const Duration(
                          milliseconds: 320,
                        ),
                        pageBuilder: (context, animation, secondaryAnimation) {
                          final isSeries =
                              movie['media_type']?.toString().toLowerCase() ==
                                  'tv' ||
                              (movie['first_air_date'] != null &&
                                  movie['release_date'] == null &&
                                  movie['name'] != null);
                          return MoviePreview(
                            movieId: movieId,
                            initialMovie: movie,
                            posterPath: poster,
                            title: title,
                            backdropPath: backdrop,
                            subtitle: subtitle,
                            backdropHeroTag: heroTag,
                            titleHeroTag: titleHeroTag,
                            isSeries: isSeries,
                          );
                        },
                        transitionsBuilder:
                            (context, animation, secondaryAnimation, child) {
                          return FadeTransition(
                            opacity: CurvedAnimation(
                              parent: animation,
                              curve: Curves.easeInOutCubic,
                            ),
                            child: child,
                          );
                        },
                      ),
                    );
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: palette.border,
                        width: 1,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: palette.isLight ? 0.14 : 0.4,
                          ),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          // Hero backdrop image
                          Hero(
                            tag: heroTag,
                            createRectTween: (begin, end) =>
                                MaterialRectCenterArcTween(
                              begin: begin,
                              end: end,
                            ),
                            flightShuttleBuilder: (
                              flightContext,
                              animation,
                              flightDirection,
                              fromHeroContext,
                              toHeroContext,
                            ) {
                              final Widget toHeroWidget =
                                  (toHeroContext.widget is Hero)
                                      ? (toHeroContext.widget as Hero).child
                                      : toHeroContext.widget;
                              return AnimatedBuilder(
                                animation: animation,
                                child: toHeroWidget,
                                builder: (context, child) {
                                  final radius = 18.0 * (1.0 - animation.value);
                                  return Material(
                                    type: MaterialType.transparency,
                                    child: ClipRRect(
                                      borderRadius:
                                          BorderRadius.circular(radius),
                                      child: child,
                                    ),
                                  );
                                },
                              );
                            },
                            child: Material(
                              type: MaterialType.transparency,
                              child: CachedNetworkImage(
                                key: ValueKey(
                                  'hero_backdrop_${movieId}_$_imageRetryEpoch',
                                ),
                                imageUrl:
                                    '${AppConstants.baseImageUrl}$backdrop',
                                fit: BoxFit.cover,
                                placeholder: (context, url) =>
                                    Shimmer.fromColors(
                                  baseColor: palette.shimmerBase,
                                  highlightColor: palette.shimmerHighlight,
                                  child: Container(color: palette.surface),
                                ),
                                errorWidget: (context, url, error) => Container(
                                  color: palette.surface,
                                  child: Icon(
                                    Icons.movie_rounded,
                                    color: palette.textMuted,
                                    size: 40,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Gradient fade
                          Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  Colors.black.withValues(alpha: 0.3),
                                  Colors.black.withValues(alpha: 0.92),
                                ],
                                stops: const [0.3, 0.6, 1.0],
                              ),
                            ),
                          ),
                          // Content details
                          Positioned(
                            left: 14,
                            right: 14,
                            bottom: 12,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 2.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: palette.accent,
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              'TOP RATED',
                                              style: TextStyle(
                                                color: palette.accentForeground,
                                                fontSize: 9.5,
                                                fontWeight: FontWeight.w900,
                                                letterSpacing: 0.4,
                                              ),
                                            ),
                                          ),
                                          if (ratingStr != '0' &&
                                              ratingStr != '0.0') ...[
                                            const SizedBox(width: 6),
                                            Row(
                                              children: [
                                                const Icon(
                                                  Icons.star_rounded,
                                                  color: Color(0xFFF5B800),
                                                  size: 14,
                                                ),
                                                const SizedBox(width: 2),
                                                Text(
                                                  ratingStr,
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Hero(
                                        tag: titleHeroTag,
                                        child: Material(
                                          type: MaterialType.transparency,
                                          child: Text(
                                            title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 16,
                                              fontWeight: FontWeight.w900,
                                              letterSpacing: -0.2,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (subtitle.isNotEmpty)
                                        Text(
                                          subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: Colors.white
                                                .withValues(alpha: 0.72),
                                            fontSize: 11.5,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(20),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black
                                            .withValues(alpha: 0.35),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.play_arrow_rounded,
                                        color: Colors.black,
                                        size: 16,
                                      ),
                                      SizedBox(width: 3),
                                      Text(
                                        'Watch',
                                        style: TextStyle(
                                          color: Colors.black,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          // Dot indicators
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(
              heroMovies.length,
              (idx) => AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: _currentHeroPage == idx ? 16 : 5,
                height: 4,
                decoration: BoxDecoration(
                  color: _currentHeroPage == idx
                      ? palette.accent
                      : palette.textMuted.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Bottom Sheet Genre Multi-Picker ───────────────────────────────────────
  void _showGenreBottomSheet() {
    HapticFeedback.lightImpact();
    final palette = AppPalette.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: palette.surface,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: wt * 0.05,
                  vertical: wt * 0.03,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: palette.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    SizedBox(height: wt * 0.04),
                    Row(
                      children: [
                        Icon(
                          Icons.movie_filter_rounded,
                          color: palette.accentInk,
                          size: 20,
                        ),
                        SizedBox(width: wt * 0.02),
                        Text(
                          'Select Genres',
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: wt * 0.044,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (_selectedGenreIds.isNotEmpty) ...[
                          SizedBox(width: wt * 0.02),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: palette.accent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${_selectedGenreIds.length}',
                              style: TextStyle(
                                color: palette.accentForeground,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                        const Spacer(),
                        if (_selectedGenreIds.isNotEmpty)
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              setSheetState(() {
                                _clearGenres();
                              });
                            },
                            child: Text(
                              'Reset',
                              style: TextStyle(
                                color: palette.danger,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                    SizedBox(height: wt * 0.035),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: ht * 0.42),
                      child: SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        child: Wrap(
                          spacing: wt * 0.025,
                          runSpacing: wt * 0.025,
                          children: _genres.map((genre) {
                            final isSelected =
                                _selectedGenreIds.contains(genre['id']);
                            return InkWell(
                              borderRadius: BorderRadius.circular(wt * 0.035),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setSheetState(() {
                                  _toggleGenre(genre['id'] as int);
                                });
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 200),
                                padding: EdgeInsets.symmetric(
                                  horizontal: wt * 0.032,
                                  vertical: wt * 0.02,
                                ),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? palette.accent
                                      : palette.surfaceElevated,
                                  borderRadius:
                                      BorderRadius.circular(wt * 0.035),
                                  border: Border.all(
                                    color: isSelected
                                        ? palette.accent
                                        : palette.border,
                                    width: 1.2,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      genre['icon'] as IconData,
                                      size: wt * 0.036,
                                      color: isSelected
                                          ? palette.accentForeground
                                          : palette.textSecondary,
                                    ),
                                    SizedBox(width: wt * 0.015),
                                    Text(
                                      genre['name'] as String,
                                      style: TextStyle(
                                        color: isSelected
                                            ? palette.accentForeground
                                            : palette.textSecondary,
                                        fontWeight: isSelected
                                            ? FontWeight.bold
                                            : FontWeight.w500,
                                        fontSize: wt * 0.032,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                    SizedBox(height: wt * 0.04),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: palette.accent,
                          foregroundColor: palette.accentForeground,
                          padding: EdgeInsets.symmetric(vertical: wt * 0.032),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(wt * 0.035),
                          ),
                        ),
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          Navigator.pop(ctx);
                        },
                        child: const Text(
                          'Apply Filters',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: wt * 0.02),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  // ── Bottom Sheet Language Picker ──────────────────────────────────────────
  void _showLanguageBottomSheet() {
    HapticFeedback.lightImpact();
    final palette = AppPalette.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: palette.surface,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: wt * 0.05,
              vertical: wt * 0.03,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: palette.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                SizedBox(height: wt * 0.04),
                Row(
                  children: [
                    Icon(
                      Icons.translate_rounded,
                      color: palette.accentInk,
                      size: 20,
                    ),
                    SizedBox(width: wt * 0.02),
                    Text(
                      'Select Language',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: wt * 0.044,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                SizedBox(height: wt * 0.035),
                Wrap(
                  spacing: wt * 0.025,
                  runSpacing: wt * 0.025,
                  children: _languages.map((lang) {
                    final isSelected = _selectedLangCode == lang['code'];
                    return InkWell(
                      borderRadius: BorderRadius.circular(wt * 0.04),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        Navigator.pop(ctx);
                        _onLanguageChange(lang['code'] as String?);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: EdgeInsets.symmetric(
                          horizontal: wt * 0.035,
                          vertical: wt * 0.022,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? palette.accent
                              : palette.surfaceElevated,
                          borderRadius: BorderRadius.circular(wt * 0.04),
                          border: Border.all(
                            color: isSelected ? palette.accent : palette.border,
                            width: 1.2,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              lang['flag'] as String? ?? '🌐',
                              style: TextStyle(fontSize: wt * 0.038),
                            ),
                            SizedBox(width: wt * 0.02),
                            Text(
                              lang['name'] as String,
                              style: TextStyle(
                                color: isSelected
                                    ? palette.accentForeground
                                    : palette.textSecondary,
                                fontWeight: isSelected
                                    ? FontWeight.bold
                                    : FontWeight.w500,
                                fontSize: wt * 0.034,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
                SizedBox(height: wt * 0.04),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildEmptyState() {
    final palette = AppPalette.of(context);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(height: ht * 0.05),
          Icon(
            Amicons.iconly_video,
            size: wt * 0.2,
            color: palette.textMuted,
          ),
          SizedBox(height: ht * 0.02),
          Text(
            _releaseCategory == HomeReleaseCategory.upcoming
                ? 'No upcoming movies found'
                : 'No movies found',
            style: TextStyle(color: palette.textSecondary, fontSize: wt * 0.045),
          ),
          SizedBox(height: ht * 0.01),
          Text(
            'Try changing the language or searching for a title',
            style: TextStyle(color: palette.textMuted, fontSize: wt * 0.032),
          ),
          SizedBox(height: ht * 0.05),
        ],
      ),
    );
  }

  Widget _buildHeroCarouselShimmer() {
    final palette = AppPalette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        wt * 0.04,
        wt * 0.01,
        wt * 0.04,
        wt * 0.03,
      ),
      child: Shimmer.fromColors(
        baseColor: palette.shimmerBase,
        highlightColor: palette.shimmerHighlight,
        period: const Duration(milliseconds: 1300),
        child: Container(
          height: wt * 0.48,
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
    );
  }

  Widget _buildShimmerLoading() {
    final palette = AppPalette.of(context);
    return Shimmer.fromColors(
      baseColor: palette.shimmerBase,
      highlightColor: palette.shimmerHighlight,
      period: const Duration(milliseconds: 1300),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: wt * 0.04),
        child: GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: 6,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: wt * 0.036,
            crossAxisSpacing: wt * 0.034,
            mainAxisExtent: wt * 0.80,
          ),
          itemBuilder: (context, index) {
            return Container(
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: palette.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(15.5),
                      ),
                      child: Container(color: palette.surfaceElevated),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          height: 13,
                          width: wt * 0.3,
                          decoration: BoxDecoration(
                            color: palette.surfaceElevated,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          height: 10,
                          width: wt * 0.2,
                          decoration: BoxDecoration(
                            color: palette.surfaceElevated,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildLoadingMoreIndicator() {
    final palette = AppPalette.of(context);
    return Container(
      padding: EdgeInsets.all(wt * 0.05),
      child: Center(
        child: LoadingAnimationWidget.progressiveDots(
          color: palette.accent,
          size: wt * 0.1,
        ),
      ),
    );
  }

  Widget _buildLoadMoreErrorFooter() {
    final palette = AppPalette.of(context);
    final bool isOffline = _loadMoreFailureType == NetworkFailureType.noInternet;
    final bool isSlow = _loadMoreFailureType == NetworkFailureType.slowOrTimeout;
    final Color accent = isOffline
        ? palette.danger
        : (isSlow ? palette.upcomingAccent : palette.accent);

    return Padding(
      // Leave right clearance so the floating scroll-to-top button never overlaps
      padding: const EdgeInsets.fromLTRB(20, 14, 72, 12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: accent.withValues(alpha: 0.35), width: 1),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  isOffline
                      ? Icons.wifi_off_rounded
                      : (isSlow
                          ? Icons.hourglass_bottom_rounded
                          : Icons.cloud_off_rounded),
                  color: accent,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isOffline
                        ? 'No internet connection'
                        : (isSlow
                            ? 'Slow connection — could not load more'
                            : (_loadMoreErrorMessage ??
                                'Could not load more movies')),
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  HapticFeedback.lightImpact();
                  pageNum++;
                  _fetchMovies(
                    isLoadMore: true,
                    skipOfflinePrecheck: true,
                  );
                },
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text(
                  'Retry Loading More',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: palette.accentForeground,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<String> _getMovieGenres(Map<String, dynamic> movie) {
    if (movie['genres'] is List) {
      return (movie['genres'] as List)
          .map((g) => g is Map ? (g['name']?.toString() ?? '') : g.toString())
          .where((s) => s.isNotEmpty)
          .toList();
    }
    final genreIds = movie['genre_ids'] as List<dynamic>? ?? [];
    final List<String> names = [];
    for (final id in genreIds) {
      final matched = _genres.firstWhere(
        (g) => g['id'] == id,
        orElse: () => <String, dynamic>{},
      );
      if (matched.isNotEmpty && matched['name'] != null) {
        names.add(matched['name'] as String);
      }
    }
    return names;
  }

  String _getMovieSubtitle(Map<String, dynamic> movie, List<String> genres) {
    final releaseDate =
        (movie['release_date'] ?? movie['first_air_date'] ?? '').toString();
    String dateOrYear =
        releaseDate.contains('-') ? releaseDate.split('-').first : releaseDate;

    if (releaseDate.isNotEmpty) {
      try {
        final parsedDate = DateTime.tryParse(releaseDate);
        if (parsedDate != null && parsedDate.isAfter(DateTime.now())) {
          const months = [
            'Jan',
            'Feb',
            'Mar',
            'Apr',
            'May',
            'Jun',
            'Jul',
            'Aug',
            'Sep',
            'Oct',
            'Nov',
            'Dec',
          ];
          dateOrYear =
              '${months[parsedDate.month - 1]} ${parsedDate.day}, ${parsedDate.year}';
        }
      } catch (_) {}
    }

    final genreText = genres.take(2).join(', ');
    if (genreText.isNotEmpty && dateOrYear.isNotEmpty) {
      return '$genreText • $dateOrYear';
    } else if (genreText.isNotEmpty) {
      return genreText;
    } else if (dateOrYear.isNotEmpty) {
      return dateOrYear;
    }
    return '';
  }

  void _navigateToPreview(dynamic movieData) {
    final Map<String, dynamic>? movie = (movieData is Map<String, dynamic>)
        ? movieData
        : null;
    final String movieId = movie != null
        ? movie['id'].toString()
        : movieData.toString();

    final List<String> genres = movie != null ? _getMovieGenres(movie) : [];
    final String subtitle =
        movie != null ? _getMovieSubtitle(movie, genres) : '';

    // Pass only authentic data from TMDB (do not inject synthetic 'tagline' or fake 'status')
    final Map<String, dynamic>? enrichedMovie = movie != null
        ? {
            ...movie,
          }
        : null;
    final bool isSeries = movie != null &&
        (movie['media_type']?.toString().toLowerCase() == 'tv' ||
            (movie['first_air_date'] != null &&
                movie['release_date'] == null &&
                movie['name'] != null));

    Navigator.push(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 380),
        reverseTransitionDuration: const Duration(milliseconds: 320),
        pageBuilder: (context, animation, secondaryAnimation) {
          return MoviePreview(
            movieId: movieId,
            initialMovie: enrichedMovie,
            posterPath: movie?['poster_path'],
            title: movie?['title'] ?? movie?['name'],
            backdropPath: movie?['backdrop_path'],
            initialGenres: null,
            subtitle: subtitle,
            heroTag: 'movie_hero_$movieId',
            titleHeroTag: 'movie_title_$movieId',
            isSeries: isSeries,
          );
        },
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeInOutCubic,
            ),
            child: child,
          );
        },
      ),
    );
  }
}

class _MovieCard extends StatelessWidget {
  final Map<String, dynamic> movie;
  final List<String> genres;
  final String subtitle;
  final int imageRetryEpoch;
  final bool isLiked;
  final bool isLiking;
  final VoidCallback onTap;
  final VoidCallback onFavorite;

  const _MovieCard({
    required this.movie,
    required this.genres,
    required this.subtitle,
    this.imageRetryEpoch = 0,
    required this.isLiked,
    required this.isLiking,
    required this.onTap,
    required this.onFavorite,
  });

  Widget _buildPosterFlightShuttle(
    BuildContext flightContext,
    Animation<double> animation,
    HeroFlightDirection flightDirection,
    BuildContext fromHeroContext,
    BuildContext toHeroContext,
  ) {
    final Widget toHeroWidget = (toHeroContext.widget is Hero)
        ? (toHeroContext.widget as Hero).child
        : toHeroContext.widget;

    return Material(
      type: MaterialType.transparency,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: toHeroWidget,
      ),
    );
  }

  Widget _buildTitleFlightShuttle(
    BuildContext flightContext,
    Animation<double> animation,
    HeroFlightDirection flightDirection,
    BuildContext fromHeroContext,
    BuildContext toHeroContext,
  ) {
    final Widget fromChild = (fromHeroContext.widget is Hero)
        ? (fromHeroContext.widget as Hero).child
        : fromHeroContext.widget;
    final Widget toChild = (toHeroContext.widget is Hero)
        ? (toHeroContext.widget as Hero).child
        : toHeroContext.widget;

    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final double progress = animation.value;
        final double fromOpacity = (1.0 - (progress * 1.8)).clamp(0.0, 1.0);
        final double toOpacity = ((progress - 0.35) * 1.5).clamp(0.0, 1.0);

        return Material(
          type: MaterialType.transparency,
          child: Stack(
            fit: StackFit.passthrough,
            alignment: Alignment.centerLeft,
            children: [
              if (fromOpacity > 0.0)
                Opacity(
                  opacity: fromOpacity,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: fromChild,
                  ),
                ),
              if (toOpacity > 0.0)
                Opacity(
                  opacity: toOpacity,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: toChild,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final posterPath = movie['poster_path'];
    final title = movie['title'] ?? movie['name'] ?? 'Unknown';
    final voteAverage = (movie['vote_average'] ?? 0).toDouble();

    final releaseDate =
        (movie['release_date'] ?? movie['first_air_date'] ?? '').toString();
    bool isUpcoming = false;
    String upcomingBadgeText = '';
    if (releaseDate.isNotEmpty) {
      try {
        final parsedDate = DateTime.tryParse(releaseDate);
        if (parsedDate != null && parsedDate.isAfter(DateTime.now())) {
          isUpcoming = true;
          const months = [
            'Jan',
            'Feb',
            'Mar',
            'Apr',
            'May',
            'Jun',
            'Jul',
            'Aug',
            'Sep',
            'Oct',
            'Nov',
            'Dec',
          ];
          upcomingBadgeText =
              '${months[parsedDate.month - 1]} ${parsedDate.day}';
        }
      } catch (_) {}
    }

    return GestureDetector(
      onTap: () {
        HapticFeedback.lightImpact();
        onTap();
      },
      child: Container(
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: palette.border, width: 1),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(
                alpha: palette.isLight ? 0.06 : 0.28,
              ),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── 1. Poster Container ──
            Expanded(
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(15),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Poster Hero
                    Hero(
                      tag: 'movie_hero_${movie['id']}',
                      createRectTween: (begin, end) =>
                          MaterialRectCenterArcTween(begin: begin, end: end),
                      flightShuttleBuilder: _buildPosterFlightShuttle,
                      child: Material(
                        type: MaterialType.transparency,
                        child: posterPath != null
                            ? CachedNetworkImage(
                                key: ValueKey(
                                  'home_poster_${movie['id']}_$imageRetryEpoch',
                                ),
                                imageUrl:
                                    'https://image.tmdb.org/t/p/w500$posterPath',
                                fit: BoxFit.cover,
                                placeholder: (context, url) => Container(
                                  color: palette.surfaceElevated,
                                  child: Center(
                                    child: LoadingAnimationWidget.fallingDot(
                                      color: palette.accent,
                                      size: 30,
                                    ),
                                  ),
                                ),
                                errorWidget: (context, url, error) =>
                                    _buildErrorImage(palette),
                              )
                            : _buildErrorImage(palette),
                      ),
                    ),

                    // Rating Badge or Upcoming Badge (Top-Left)
                    if (isUpcoming && upcomingBadgeText.isNotEmpty)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: palette.upcomingAccent.withValues(
                                alpha: 0.65,
                              ),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.hourglass_top_rounded,
                                color: palette.upcomingAccent,
                                size: 10,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                upcomingBadgeText,
                                style: TextStyle(
                                  color: palette.upcomingAccent,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    else if (voteAverage > 0)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: const Color(0xFFF5B800).withValues(
                                alpha: 0.45,
                              ),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.star_rounded,
                                color: Color(0xFFF5B800),
                                size: 12,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                voteAverage.toStringAsFixed(1),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                    // Favorite Button (Top-Right)
                    Positioned(
                      top: 7,
                      right: 7,
                      child: GestureDetector(
                        onTap: () {
                          HapticFeedback.lightImpact();
                          onFavorite();
                        },
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.56),
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                            child: isLiking
                                ? LoadingAnimationWidget.fallingDot(
                                    color: Colors.red,
                                    size: 14,
                                  )
                                : Icon(
                                    isLiked
                                        ? Amicons.iconly_heart_fill
                                        : Amicons.iconly_heart,
                                    color: isLiked ? Colors.red : Colors.white,
                                    size: 15,
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── 2. Movie Name & Info Below Poster ──
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Hero(
                    tag: 'movie_title_${movie['id']}',
                    createRectTween: (begin, end) =>
                        MaterialRectCenterArcTween(begin: begin, end: end),
                    flightShuttleBuilder: _buildTitleFlightShuttle,
                    child: Material(
                      type: MaterialType.transparency,
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.1,
                        ),
                      ),
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isUpcoming
                            ? palette.upcomingAccent
                            : palette.textSecondary,
                        fontSize: 11.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorImage(AppPalette palette) {
    return Container(
      color: palette.surfaceElevated,
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.movie_outlined, color: palette.textMuted, size: 28),
            const SizedBox(height: 4),
            Text(
              'No Poster',
              style: TextStyle(color: palette.textMuted, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}
