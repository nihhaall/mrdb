import 'package:flutter_test/flutter_test.dart';
import 'package:mrdb/widgets/vidspeed_player_page.dart';

void main() {
  group('VidspeedPlayerPage.isPlayableStreamUrl', () {
    test('accepts HLS playlists, direct video files, and cno-proxy streams', () {
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'https://cdn.example.com/hls/master.m3u8?token=abc',
        ),
        isTrue,
      );
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'https://cdn.example.com/movies/fight_club.mp4',
        ),
        isTrue,
      );
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'https://ww1.vidspeed.sbs/cno-proxy.php?url=https%3A%2F%2Fedge.example.com%2Fstream%2Findex.m3u8',
        ),
        isTrue,
      );
    });

    test('rejects ads, segments, subtitles, assets, and embed HTML pages', () {
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'https://ww1.vidspeed.sbs/embed/movie/550',
        ),
        isFalse,
      );
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'https://cdn.example.com/hls/seg-0001.ts',
        ),
        isFalse,
      );
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'https://cdn.example.com/hls/seg-0001.m4s',
        ),
        isFalse,
      );
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'https://cdn.example.com/subs/en.vtt',
        ),
        isFalse,
      );
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'https://googleads.g.doubleclick.net/pagead/video.mp4',
        ),
        isFalse,
      );
      expect(
        VidspeedPlayerPage.isPlayableStreamUrl(
          'blob:https://ww1.vidspeed.sbs/123456',
        ),
        isFalse,
      );
    });
  });

  group('VidspeedPlayerPage.sanitizeStreamHeaders', () {
    test('keeps safe upstream headers, drops range/host, and ensures Referer', () {
      final cleaned = VidspeedPlayerPage.sanitizeStreamHeaders(
        {
          'referer': 'https://ww1.vidspeed.sbs/',
          'Origin': 'https://ww1.vidspeed.sbs',
          'user-agent': 'Mozilla/5.0',
          'Host': 'cdn.example.com',
          'Range': 'bytes=0-100',
          'Accept-Encoding': 'gzip, deflate',
        },
        fallbackReferer: 'https://vidspeed.sbs/',
      );

      expect(cleaned, {
        'Referer': 'https://ww1.vidspeed.sbs/',
        'Origin': 'https://ww1.vidspeed.sbs',
        'User-Agent': 'Mozilla/5.0',
      });

      final defaulted = VidspeedPlayerPage.sanitizeStreamHeaders(
        null,
        fallbackReferer: 'https://ww1.vidspeed.sbs/',
      );
      expect(defaulted, {'Referer': 'https://ww1.vidspeed.sbs/'});
    });
  });

  group('VidspeedPlayerPage.parseAudioSourcesFromHtml', () {
    test('extracts dubbed/multi-language servers and resolves TV/movie placeholders', () {
      const sampleHtml = '''
<script>
var FSTREAM_PLAYER_SETTINGS = {"autoNext":"1","backupServers":[
  {"label":"4K Server","url":"https://embed.beamcube.top/embed/tv/{tmdb_id}/{season}/{episode}"},
  {"label":"Multi Language","url":"https://play4u.org/series/tt0903747/s-{season_pad}/ep-{episode_pad}"},
  {"label":"Hindi Dub","url":"https://nxsha.space/embed/tv/{tmdb_id}/{season}/{episode}?lang=hi"}
]};
</script>
''';

      final options = VidspeedPlayerPage.parseAudioSourcesFromHtml(
        sampleHtml,
        tmdbId: 1396,
        season: 2,
        episode: 5,
      );

      expect(options.length, 4);
      expect(options.first.id, 'default');
      expect(options.first.label, 'Original / Default');
      expect(options[1].label, 'Multi Language');
      expect(
        options[1].url,
        'https://play4u.org/series/tt0903747/s-02/ep-05',
      );
      expect(options[2].label, 'Hindi Dub');
      expect(
        options[2].url,
        'https://nxsha.space/embed/tv/1396/2/5?lang=hi',
      );
      expect(
        options[3].url,
        'https://embed.beamcube.top/embed/tv/1396/2/5',
      );
    });
  });

  group('VidspeedPlayerPage.parseMultiAudioLanguagesFromHtml', () {
    test('extracts individual languages inside Multi Language server HTML', () {
      const multiHtml = '''
<script>
var __BOOT = {"streams":[{"id":18,"languages":[{"id":1,"code":"en","name":"English"},{"id":2,"code":"hi","name":"Hindi"},{"id":3,"code":"ta","name":"Tamil"}]}]};
</script>
''';

      final langs = VidspeedPlayerPage.parseMultiAudioLanguagesFromHtml(
        multiHtml,
      );
      expect(langs.length, 3);
      expect(langs[0], (code: 'en', name: 'English'));
      expect(langs[1], (code: 'hi', name: 'Hindi'));
      expect(langs[2], (code: 'ta', name: 'Tamil'));
    });
  });
}
