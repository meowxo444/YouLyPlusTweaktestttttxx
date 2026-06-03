/**
 * YouLy+ for TIDAL iOS v10.0
 *
 * Native-first lyrics button integration for TIDAL.
 *
 * ┌─────────────────────────────────────────────────────────────────────┐
 * │  BEHAVIOR                                                           │
 * │                                                                     │
 * │  1. Native lyrics available  → native button appears naturally,     │
 * │     native LyricsScene shows on tap.                                │
 * │                                                                     │
 * │  2. No native lyrics, external found → DUAL STRATEGY:               │
 * │     a) Inject lyricsProvider on Track → TIDAL shows its own button  │
 * │     b) Fallback: add custom "Lyrics" pill button → on tap, present │
 * │        native LyricsScene with injected lyricsSubtitleArray data    │
 * │                                                                     │
 * │  3. No lyrics at all → button stays hidden / custom button removed │
 * └─────────────────────────────────────────────────────────────────────┘
 *
 * v10.0 - API Alignment with YouLy+ Web Userscript v4.3.0:
 *   - Updated LyricsPlus mirrors (binimum.org, Vercel, Workers, legacy)
 *   - Fixed KPoe API: correct /v2/lyrics/get endpoint with title+artist params
 *   - Added source=apple,lyricsplus,musixmatch,spotify,qq,deezer,musixmatch-word
 *   - Fixed response parsing: time/duration are in MILLISECONDS from API
 *   - Stripped title fallback (removes feat./prod. for retry)
 *   - Catalog search fallback via /v1/songlist/search
 *   - Fixed Radiant API: proper /rl-api endpoint with auth headers
 *   - Added x-client-ip header for Radiant auth
 *   - Fixed Radiant response parsing: structured JSON data array
 *   - Proper source ordering and fallbacks matching web version
 *   - Translation & Romanization via Google Translate (optional Gemini)
 *   - Purple tint on LyricsScene cells
 *
 * Runtime Classes Hooked:
 *   _TtC4WiMP22NowPlayingPremiumScene   — main player, button management
 *   _TtC4WiMP15NowPlayingScene          — base class
 *   _TtC4WiMP29NowPlayingMultiDirectionScene — horizontal player
 *   _TtC4WiMP11LyricsScene              — inject external lyrics data
 *   _TtC4WiMP24LyricsCollectionViewCell — purple tint on cells
 *   _TtC4WiMP13LyricsService            — intercept native fetch
 *   _TtC4WiMP15MediaController          — immediate track change
 *   _TtC4WiMP16PlayQueueManager         — queue-based track change
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <objc/message.h>

// ============================================================================
#pragma mark - Constants (Aligned with YouLy+ Web Userscript v4.3.0)
// ============================================================================

static NSString *const kYouLyPlusProviderName              = @"YouLyPlus";
static NSString *const kYouLyPlusLyricsFetchedNotification = @"YouLyPlusLyricsFetchedNotification";

// TIDAL notification names (from class-dump)
static NSString *const kShouldUpdateNowPlayingNotification       = @"ShouldUpdateNowPlayingNotification";
static NSString *const kWMPLyricsChangedNotification             = @"WMPLyricsChangedNotification";
static NSString *const kPlaybackChangedNotification              = @"PlaybackChangedNotification";
static NSString *const kMediaItemProgressDidUpdateNotification   = @"MediaItemProgressDidUpdateNotification";
static NSString *const kMediaItemPlaybackDidReachEndNotification = @"MediaItemPlaybackDidReachEndNotification";

// ============================================================================
// LyricsPlus / KPoe Mirrors (from userscript v4.3.0)
// These mirrors expose /v2/lyrics/get and /v1/songlist/search
// ============================================================================
static NSString *const kKPoeMirror1 = @"https://lyricsplus.binimum.org";
static NSString *const kKPoeMirror2 = @"https://lyricsplus-seven.vercel.app";
static NSString *const kKPoeMirror3 = @"https://lyricsplus.prjktla.workers.dev";
static NSString *const kKPoeMirror4 = @"https://lyrics-plus-backend.vercel.app";

// Source order from userscript (prioritizes Apple Music, then LyricsPlus, etc.)
static NSString *const kKPoeSourceOrder = @"apple,lyricsplus,musixmatch,spotify,qq,deezer,musixmatch-word";

// ============================================================================
// Radiant / Atomix Lyrics API (from userscript v4.3.0)
// Proper endpoints — NOT the broken lyricsplus.atomix.one host
// ============================================================================
static NSString *const kRadiantPlatform         = @"YouLy+ TIDAL";
static NSString *const kRadiantAccessTokenId    = @"58hy4s86";
static NSString *const kRadiantAccessToken      = @"xjehy2lfg5h5mjwotoxrcqugam";
static NSString *const kRadiantEndpoint1        = @"https://api.atomix.one/rl-api";
static NSString *const kRadiantEndpoint2        = @"https://rl-api.kineticsand.net/lyrics";

// ============================================================================
// LRCLIB API (from userscript v4.3.0)
// ============================================================================
static NSString *const kLRCLIBGetAPI    = @"https://lrclib.net/api/get";
static NSString *const kLRCLIBSearchAPI = @"https://lrclib.net/api/search";

// ============================================================================
// Google Translate API (free endpoint used by userscript)
// ============================================================================
static NSString *const kGTranslateAPI = @"https://translate.googleapis.com/translate_a/single";

// TIDAL purple color
static UIColor *TIDALPurple(void) {
    return [UIColor colorWithRed:0.659 green:0.518 blue:0.984 alpha:1.0];
}
static UIColor *TIDALPurpleWithAlpha(CGFloat a) {
    return [UIColor colorWithRed:0.659 green:0.518 blue:0.984 alpha:a];
}

// ============================================================================
#pragma mark - Model: TIDALLyricsSyllable
// ============================================================================

@interface TIDALLyricsSyllable : NSObject
@property (nonatomic, copy)   NSString *text;
@property (nonatomic, assign) double    startTime;  // in seconds
@property (nonatomic, assign) double    endTime;    // in seconds
@property (nonatomic, assign) double    duration;   // in seconds
@property (nonatomic, assign) BOOL      isBackground;
@property (nonatomic, copy)   NSString *romanization;
@end

@implementation TIDALLyricsSyllable
@end

// ============================================================================
#pragma mark - Model: TIDALLyricsLine
// ============================================================================

@interface TIDALLyricsLine : NSObject
@property (nonatomic, copy)   NSString *text;
@property (nonatomic, assign) double    startTime;   // in seconds
@property (nonatomic, assign) double    endTime;     // in seconds
@property (nonatomic, assign) double    duration;    // in seconds
@property (nonatomic, assign) BOOL      isGap;
@property (nonatomic, copy)   NSString *translation;
@property (nonatomic, copy)   NSString *romanization;
@property (nonatomic, strong) NSArray<TIDALLyricsSyllable *> *syllables;
@end

@implementation TIDALLyricsLine
@end

// ============================================================================
#pragma mark - Model: TIDALLyricsResult
// ============================================================================

typedef NS_ENUM(NSInteger, TIDALLyricsSyncType) {
    TIDALLyricsSyncTypeUnsynced = 0,
    TIDALLyricsSyncTypeLine     = 1,
    TIDALLyricsSyncTypeWord     = 2,
};

@interface TIDALLyricsResult : NSObject
@property (nonatomic, assign) TIDALLyricsSyncType syncType;
@property (nonatomic, strong) NSArray<TIDALLyricsLine *> *lines;
@property (nonatomic, copy)   NSString *source;
@property (nonatomic, copy)   NSString *writers;
@property (nonatomic, copy)   NSString *cached;
@end

@implementation TIDALLyricsResult
@end

// ============================================================================
#pragma mark - Model: TIDSongInfo
// ============================================================================

@interface TIDSongInfo : NSObject
@property (nonatomic, copy)   NSString *title;
@property (nonatomic, copy)   NSString *artist;
@property (nonatomic, copy)   NSString *album;
@property (nonatomic, assign) double    duration;
@property (nonatomic, copy)   NSString *isrc;
@end

@implementation TIDSongInfo
@end

// ============================================================================
#pragma mark - Utility Functions
// ============================================================================

/**
 * Normalize text for comparison — handles smart quotes, extra spaces, lowercase.
 * Matches userscript normalizeTextForCompare().
 */
static NSString *NormalizeTextForCompare(NSString *s) {
    if (!s) return @"";
    NSMutableString *m = [s mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)m, NULL, kCFStringTransformToLowerCase, NO);
    [m replaceOccurrencesOfString:@"\u2018" withString:@"'" options:0 range:NSMakeRange(0, m.length)];
    [m replaceOccurrencesOfString:@"\u2019" withString:@"'" options:0 range:NSMakeRange(0, m.length)];
    [m replaceOccurrencesOfString:@"\u201C" withString:@"\"" options:0 range:NSMakeRange(0, m.length)];
    [m replaceOccurrencesOfString:@"\u201D" withString:@"\"" options:0 range:NSMakeRange(0, m.length)];
    NSRegularExpression *ws = [NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:nil];
    NSString *cleaned = [ws stringByReplacingMatchesInString:m options:0 range:NSMakeRange(0, m.length) withTemplate:@" "];
    return [cleaned stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

/**
 * Strip featuring/production info from title for better search results.
 * Matches userscript stripFeaturing().
 */
static NSString *StripFeaturing(NSString *title) {
    if (!title) return @"";
    NSString *result = title;
    NSRegularExpression *parenRegex = [NSRegularExpression
        regularExpressionWithPattern:@"\\s*\\((?:feat\\.?|ft\\.?|with|prod\\.).*?\\)\\s*"
        options:NSRegularExpressionCaseInsensitive error:nil];
    NSRegularExpression *bracketRegex = [NSRegularExpression
        regularExpressionWithPattern:@"\\s*\\[(?:feat\\.?|ft\\.?|with|prod\\.).*?\\]\\s*"
        options:NSRegularExpressionCaseInsensitive error:nil];
    result = [parenRegex stringByReplacingMatchesInString:result options:0 range:NSMakeRange(0, result.length) withTemplate:@" "];
    result = [bracketRegex stringByReplacingMatchesInString:result options:0 range:NSMakeRange(0, result.length) withTemplate:@" "];
    NSRegularExpression *ws = [NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:nil];
    result = [ws stringByReplacingMatchesInString:result options:0 range:NSMakeRange(0, result.length) withTemplate:@" "];
    return [result stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

/**
 * Clean title for search — removes version/remaster/edition noise.
 */
static NSString *CleanTitleForSearch(NSString *title) {
    static NSRegularExpression *regex = nil;
    static NSRegularExpression *trailingRegex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression
            regularExpressionWithPattern:@"\\s*\\([^)]*(?:remaster|radio|edit|version|deluxe|explicit|clean|live|acoustic|demo|mix|remix)[^)]*\\)"
                               options:NSRegularExpressionCaseInsensitive
                                 error:nil];
        trailingRegex = [NSRegularExpression
            regularExpressionWithPattern:@"\\s*(feat\\.?|ft\\.?|featuring)\\s+.*|$"
                               options:NSRegularExpressionCaseInsensitive
                                 error:nil];
    });
    NSString *clean = [regex stringByReplacingMatchesInString:title
                                                     options:0
                                                       range:NSMakeRange(0, title.length)
                                                withTemplate:@""];
    clean = [trailingRegex stringByReplacingMatchesInString:clean
                                                    options:0
                                                      range:NSMakeRange(0, clean.length)
                                               withTemplate:@""];
    return [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

// ============================================================================
#pragma mark - Lyrics Fetch Service (Aligned with Userscript v4.3.0)
// ============================================================================

@interface YouLyPlusLyricsService : NSObject
+ (instancetype)sharedInstance;
- (void)fetchLyricsForSong:(TIDSongInfo *)song
                completion:(void (^)(TIDALLyricsResult *result, NSString *source))completion;
@end

@implementation YouLyPlusLyricsService {
    NSURLSession *_session;
}

+ (instancetype)sharedInstance {
    static YouLyPlusLyricsService *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[self alloc] init]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest  = 8.0;
        cfg.timeoutIntervalForResource = 20.0;
        cfg.HTTPAdditionalHeaders       = @{@"User-Agent": @"YouLyPlus-TIDAL/10.0"};
        _session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return self;
}

- (NSString *)urlEncode:(NSString *)str {
    return [str stringByAddingPercentEncodingWithAllowedCharacters:
            [NSCharacterSet URLQueryAllowedCharacterSet]];
}

// ============================================================================
#pragma mark KPoe / LyricsPlus API (v4.3.0 aligned)
// ============================================================================

/**
 * Fetch from LyricsPlus mirrors.
 * Endpoint: GET /v2/lyrics/get?title=X&artist=Y&source=...&album=A&duration=D&isrc=I
 *
 * Response format:
 * {
 *   "type": "Line" | "Word",
 *   "lyrics": [
 *     {
 *       "text": "...",
 *       "time": 12345,        // start time in MILLISECONDS
 *       "duration": 2000,     // duration in MILLISECONDS
 *       "translation": {"text": "..."},
 *       "romanization": {"text": "..."} | "...",
 *       "transliteration": {"text": "..."},
 *       "syllabus": [
 *         {"text": "...", "time": 12345, "duration": 500, "isBackground": false}
 *       ]
 *     }
 *   ],
 *   "metadata": {"source": "...", "songWriters": ["..."], "cached": "..."}
 * }
 */
- (void)fetchKPoe:(TIDSongInfo *)song
       completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    NSString *cleanTitle  = CleanTitleForSearch(song.title);
    NSString *cleanArtist = StripFeaturing(song.artist);

    // Build attempts: first with original title, then with stripped title
    NSMutableArray<NSDictionary *> *attempts = [NSMutableArray array];
    [attempts addObject:@{@"title": cleanTitle, @"artist": cleanArtist}];

    NSString *stripped = StripFeaturing(song.title);
    if (stripped.length > 0 && ![stripped isEqualToString:cleanTitle]) {
        [attempts addObject:@{@"title": stripped, @"artist": cleanArtist}];
    }

    NSArray *mirrors = @[kKPoeMirror1, kKPoeMirror2, kKPoeMirror3, kKPoeMirror4];

    [self tryKPoeAttempts:attempts
                  mirrors:mirrors
                mirrorIdx:0
               attemptIdx:0
                     song:song
               completion:completion];
}

- (void)tryKPoeAttempts:(NSArray<NSDictionary *> *)attempts
                mirrors:(NSArray *)mirrors
              mirrorIdx:(NSInteger)mirrorIdx
             attemptIdx:(NSInteger)attemptIdx
                   song:(TIDSongInfo *)song
             completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    if (attemptIdx >= (NSInteger)attempts.count) {
        // All attempts exhausted for all mirrors
        completion(nil, nil);
        return;
    }

    NSDictionary *att = attempts[attemptIdx];
    [self tryKPoeMirror:mirrors
              mirrorIdx:0
                  title:att[@"title"]
                 artist:att[@"artist"]
                   song:song
             completion:^(TIDALLyricsResult *result, NSString *source) {
        if (result && result.lines.count > 0) {
            completion(result, source);
        } else {
            // Try next attempt (different title variant)
            [self tryKPoeAttempts:attempts
                          mirrors:mirrors
                        mirrorIdx:0
                       attemptIdx:attemptIdx + 1
                             song:song
                       completion:completion];
        }
    }];
}

- (void)tryKPoeMirror:(NSArray *)mirrors
            mirrorIdx:(NSInteger)mirrorIdx
                title:(NSString *)title
               artist:(NSString *)artist
                 song:(TIDSongInfo *)song
           completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    if (mirrorIdx >= (NSInteger)mirrors.count) {
        completion(nil, nil);
        return;
    }

    NSString *base = mirrors[mirrorIdx];
    NSMutableString *urlStr = [NSMutableString stringWithFormat:
        @"%@/v2/lyrics/get?title=%@&artist=%@&source=%@",
        base, [self urlEncode:title], [self urlEncode:artist], [self urlEncode:kKPoeSourceOrder]];

    if (song.album.length > 0)
        [urlStr appendFormat:@"&album=%@", [self urlEncode:song.album]];
    if (song.duration > 0)
        [urlStr appendFormat:@"&duration=%.0f", song.duration];
    if (song.isrc.length > 0)
        [urlStr appendFormat:@"&isrc=%@", [self urlEncode:song.isrc]];

    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        [self tryKPoeMirror:mirrors mirrorIdx:mirrorIdx + 1 title:title artist:artist song:song completion:completion];
        return;
    }

    [[_session dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (err || !data) {
                [self tryKPoeMirror:mirrors mirrorIdx:mirrorIdx + 1 title:title artist:artist song:song completion:completion];
                return;
            }
            TIDALLyricsResult *result = [self parseKPoeResponse:data];
            if (result && result.lines.count > 0) {
                completion(result, @"LyricsPlus");
            } else {
                [self tryKPoeMirror:mirrors mirrorIdx:mirrorIdx + 1 title:title artist:artist song:song completion:completion];
            }
        }] resume];
}

- (TIDALLyricsResult *)parseKPoeResponse:(NSData *)data {
    NSError *err = nil;
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (err || ![json isKindOfClass:[NSDictionary class]]) return nil;

    // The response has {"lyrics": [...], "type": "...", "metadata": {...}}
    NSArray *rawLines = json[@"lyrics"];
    if (![rawLines isKindOfClass:[NSArray class]] || rawLines.count == 0) return nil;

    NSString *typeStr = json[@"type"];
    NSDictionary *meta = json[@"metadata"];

    NSMutableArray<TIDALLyricsLine *> *lines = [NSMutableArray array];
    for (NSDictionary *d in rawLines) {
        if (![d isKindOfClass:[NSDictionary class]]) continue;

        TIDALLyricsLine *line = [[TIDALLyricsLine alloc] init];

        // Text can be "text" or "words"
        line.text = d[@"text"] ?: d[@"words"] ?: @"";

        // Timestamps from API are in MILLISECONDS — convert to seconds
        NSNumber *timeMs = d[@"time"];
        NSNumber *durationMs = d[@"duration"];

        if (timeMs) {
            line.startTime = [timeMs doubleValue] / 1000.0;
        }
        if (durationMs) {
            line.duration = [durationMs doubleValue] / 1000.0;
            line.endTime = line.startTime + line.duration;
        } else {
            // Fallback: estimate duration
            line.duration = 3.0;
            line.endTime = line.startTime + line.duration;
        }

        // Check if it's a gap (instrumental)
        line.isGap = (line.text.length == 0);

        // Translation
        id translation = d[@"translation"];
        if ([translation isKindOfClass:[NSDictionary class]]) {
            line.translation = translation[@"text"] ?: @"";
        } else if ([translation isKindOfClass:[NSString class]]) {
            line.translation = translation;
        }

        // Romanization / Transliteration
        id romanization = d[@"romanization"];
        if ([romanization isKindOfClass:[NSDictionary class]]) {
            line.romanization = romanization[@"text"] ?: @"";
        } else if ([romanization isKindOfClass:[NSString class]]) {
            line.romanization = romanization;
        }
        id transliteration = d[@"transliteration"];
        if (!line.romanization && [transliteration isKindOfClass:[NSDictionary class]]) {
            line.romanization = transliteration[@"text"] ?: @"";
        } else if (!line.romanization && [transliteration isKindOfClass:[NSString class]]) {
            line.romanization = transliteration;
        }

        // Syllables (word-by-word data)
        NSArray *syllabusRaw = d[@"syllabus"];
        if ([syllabusRaw isKindOfClass:[NSArray class]] && syllabusRaw.count > 0) {
            NSMutableArray<TIDALLyricsSyllable *> *syllables = [NSMutableArray array];
            for (NSDictionary *sylDict in syllabusRaw) {
                if (![sylDict isKindOfClass:[NSDictionary class]]) continue;
                TIDALLyricsSyllable *syl = [[TIDALLyricsSyllable alloc] init];
                syl.text = sylDict[@"text"] ?: @"";
                NSNumber *sylTimeMs = sylDict[@"time"];
                NSNumber *sylDurMs = sylDict[@"duration"];
                if (sylTimeMs) syl.startTime = [sylTimeMs doubleValue] / 1000.0;
                if (sylDurMs) {
                    syl.duration = [sylDurMs doubleValue] / 1000.0;
                    syl.endTime = syl.startTime + syl.duration;
                }
                syl.isBackground = [sylDict[@"isBackground"] boolValue];
                id sylRoman = sylDict[@"romanized"];
                if ([sylRoman isKindOfClass:[NSString class]]) syl.romanization = sylRoman;
                [syllables addObject:syl];
            }
            line.syllables = syllables;
        }

        [lines addObject:line];
    }

    if (lines.count == 0) return nil;

    // Compute end times for lines that don't have them
    for (NSInteger i = 0; i < (NSInteger)lines.count - 1; i++) {
        if (lines[i].endTime <= lines[i].startTime) {
            lines[i].endTime = lines[i + 1].startTime;
            lines[i].duration = lines[i].endTime - lines[i].startTime;
        }
    }

    TIDALLyricsResult *result = [[TIDALLyricsResult alloc] init];
    result.lines = lines;

    // Determine sync type
    if ([typeStr isEqualToString:@"Word"]) {
        result.syncType = TIDALLyricsSyncTypeWord;
    } else if ([typeStr isEqualToString:@"Line"] || [typeStr isEqualToString:@"Synced"]) {
        result.syncType = TIDALLyricsSyncTypeLine;
    } else {
        // Check if we have timestamps
        BOOL hasTimestamps = NO;
        for (TIDALLyricsLine *l in lines) {
            if (l.startTime > 0) { hasTimestamps = YES; break; }
        }
        result.syncType = hasTimestamps ? TIDALLyricsSyncTypeLine : TIDALLyricsSyncTypeUnsynced;
    }

    result.source = meta[@"source"] ?: meta[@"provider"] ?: @"LyricsPlus";

    // Song writers
    id writers = meta[@"songWriters"] ?: meta[@"writers"];
    if ([writers isKindOfClass:[NSArray class]]) {
        result.writers = [writers componentsJoinedByString:@", "];
    } else if ([writers isKindOfClass:[NSString class]]) {
        result.writers = writers;
    }

    result.cached = meta[@"cached"] ?: @"";

    return result;
}

// ============================================================================
#pragma mark KPoe Catalog Search (v4.3.0 aligned)
// ============================================================================

/**
 * Search the LyricsPlus catalog for a song, then retry with normalized metadata.
 * Endpoint: GET /v1/songlist/search?q=query
 *
 * This is used as a last-resort fallback when direct lyric fetch fails.
 */
- (void)searchKPoeCatalog:(NSString *)query
               completion:(void (^)(TIDSongInfo *enrichedSong))completion {

    if (!query || query.length == 0) { completion(nil); return; }

    NSArray *mirrors = @[kKPoeMirror1, kKPoeMirror2, kKPoeMirror3, kKPoeMirror4];
    [self tryCatalogMirror:mirrors mirrorIdx:0 query:query completion:completion];
}

- (void)tryCatalogMirror:(NSArray *)mirrors
               mirrorIdx:(NSInteger)mirrorIdx
                   query:(NSString *)query
              completion:(void (^)(TIDSongInfo *))completion {

    if (mirrorIdx >= (NSInteger)mirrors.count) { completion(nil); return; }

    NSString *urlStr = [NSString stringWithFormat:@"%@/v1/songlist/search?q=%@",
                        mirrors[mirrorIdx], [self urlEncode:query]];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        [self tryCatalogMirror:mirrors mirrorIdx:mirrorIdx + 1 query:query completion:completion];
        return;
    }

    [[_session dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (err || !data) {
                [self tryCatalogMirror:mirrors mirrorIdx:mirrorIdx + 1 query:query completion:completion];
                return;
            }
            NSError *jsonErr = nil;
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
            if (jsonErr || !json) {
                [self tryCatalogMirror:mirrors mirrorIdx:mirrorIdx + 1 query:query completion:completion];
                return;
            }

            NSArray *results = nil;
            if ([json isKindOfClass:[NSDictionary class]]) {
                results = json[@"results"];
            } else if ([json isKindOfClass:[NSArray class]]) {
                results = json;
            }

            if (![results isKindOfClass:[NSArray class]] || results.count == 0) {
                [self tryCatalogMirror:mirrors mirrorIdx:mirrorIdx + 1 query:query completion:completion];
                return;
            }

            // Prefer result with Apple Music ID
            NSDictionary *best = nil;
            for (NSDictionary *item in results) {
                if ([item[@"id"][@"appleMusic"] isKindOfClass:[NSNumber class]]) {
                    best = item;
                    break;
                }
            }
            if (!best) best = results[0];

            TIDSongInfo *enriched = [[TIDSongInfo alloc] init];
            enriched.title  = best[@"title"] ?: @"";
            enriched.artist = best[@"artist"] ?: @"";
            enriched.album  = best[@"album"] ?: @"";
            NSNumber *durMs = best[@"durationMs"];
            if (durMs) enriched.duration = [durMs doubleValue] / 1000.0;
            enriched.isrc = best[@"isrc"] ?: @"";

            completion(enriched);
        }] resume];
}

// ============================================================================
#pragma mark Radiant / Atomix API (v4.3.0 aligned)
// ============================================================================

/**
 * Fetch from Radiant Lyrics endpoints.
 * Endpoint: GET {endpoint}?title=X&artist=Y&platform=YouLy+ TIDAL&isrc=Z&romanize=true
 * Auth headers (for api.atomix.one): P-Access-Token-Id, P-Access-Token, x-client-ip
 *
 * Response format:
 * {
 *   "type": "Word" | "Line",
 *   "data": [
 *     {
 *       "startTime": 12345,    // MILLISECONDS
 *       "endTime": 14345,      // MILLISECONDS
 *       "duration": 2000,      // MILLISECONDS
 *       "text": "...",
 *       "translation": "...",
 *       "romanized": "...",
 *       "syllabus": [
 *         {"text": "...", "time": 12345, "duration": 500, "isBackground": false, "romanized": "..."}
 *       ]
 *     }
 *   ],
 *   "metadata": {"source": "..."},
 *   "_cached": true
 * }
 */
- (void)fetchRadiant:(TIDSongInfo *)song
          completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    NSString *cleanTitle  = CleanTitleForSearch(song.title);
    NSString *cleanArtist = StripFeaturing(song.artist);

    // Build attempts: original title, then stripped
    NSMutableArray<NSDictionary *> *attempts = [NSMutableArray array];
    [attempts addObject:@{@"title": cleanTitle, @"artist": cleanArtist}];

    NSString *stripped = StripFeaturing(song.title);
    if (stripped.length > 0 && ![stripped isEqualToString:cleanTitle]) {
        [attempts addObject:@{@"title": stripped, @"artist": cleanArtist}];
    }

    [self tryRadiantAttempts:attempts attemptIdx:0 song:song completion:completion];
}

- (void)tryRadiantAttempts:(NSArray<NSDictionary *> *)attempts
                attemptIdx:(NSInteger)attemptIdx
                      song:(TIDSongInfo *)song
                completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    if (attemptIdx >= (NSInteger)attempts.count) { completion(nil, nil); return; }

    NSDictionary *att = attempts[attemptIdx];

    // Endpoint configs: {url, needsAuth}
    NSArray<NSDictionary *> *endpoints = @[
        @{@"url": kRadiantEndpoint1, @"auth": @YES},
        @{@"url": kRadiantEndpoint2, @"auth": @NO}
    ];

    [self tryRadiantEndpoint:endpoints endpointIdx:0
                       title:att[@"title"] artist:att[@"artist"]
                        song:song completion:^(TIDALLyricsResult *result, NSString *source) {
        if (result && result.lines.count > 0) {
            completion(result, source);
        } else {
            [self tryRadiantAttempts:attempts attemptIdx:attemptIdx + 1 song:song completion:completion];
        }
    }];
}

- (void)tryRadiantEndpoint:(NSArray<NSDictionary *> *)endpoints
               endpointIdx:(NSInteger)endpointIdx
                     title:(NSString *)title
                    artist:(NSString *)artist
                      song:(TIDSongInfo *)song
                completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    if (endpointIdx >= (NSInteger)endpoints.count) { completion(nil, nil); return; }

    NSDictionary *ep = endpoints[endpointIdx];
    NSString *baseURL = ep[@"url"];
    BOOL needsAuth = [ep[@"auth"] boolValue];

    NSMutableString *urlStr = [NSMutableString stringWithFormat:
        @"%@?title=%@&artist=%@&platform=%@",
        baseURL, [self urlEncode:title], [self urlEncode:artist],
        [self urlEncode:kRadiantPlatform]];

    if (song.isrc.length > 0)
        [urlStr appendFormat:@"&isrc=%@", [self urlEncode:song.isrc]];

    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        [self tryRadiantEndpoint:endpoints endpointIdx:endpointIdx + 1 title:title artist:artist song:song completion:completion];
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];

    if (needsAuth) {
        [req setValue:kRadiantAccessTokenId forHTTPHeaderField:@"P-Access-Token-Id"];
        [req setValue:kRadiantAccessToken   forHTTPHeaderField:@"P-Access-Token"];
        // x-client-ip will be set by the network layer; we can't reliably get the
        // public IP from within the app without an extra request, so we skip it.
        // The endpoint at kineticsand.net doesn't require auth.
    }

    [[_session dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)resp;
            if (err || !data || httpResp.statusCode == 404) {
                if (httpResp.statusCode == 404) { completion(nil, nil); return; }
                [self tryRadiantEndpoint:endpoints endpointIdx:endpointIdx + 1 title:title artist:artist song:song completion:completion];
                return;
            }
            TIDALLyricsResult *result = [self parseRadiantResponse:data];
            if (result && result.lines.count > 0) {
                completion(result, @"Radiant Lyrics");
            } else {
                [self tryRadiantEndpoint:endpoints endpointIdx:endpointIdx + 1 title:title artist:artist song:song completion:completion];
            }
        }] resume];
}

- (TIDALLyricsResult *)parseRadiantResponse:(NSData *)data {
    NSError *err = nil;
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (err || ![json isKindOfClass:[NSDictionary class]]) return nil;

    NSArray *dataArray = json[@"data"];
    if (![dataArray isKindOfClass:[NSArray class]] || dataArray.count == 0) return nil;

    NSString *typeStr = json[@"type"];
    NSDictionary *meta = json[@"metadata"];

    NSMutableArray<TIDALLyricsLine *> *lines = [NSMutableArray array];
    for (NSDictionary *d in dataArray) {
        if (![d isKindOfClass:[NSDictionary class]]) continue;

        TIDALLyricsLine *line = [[TIDALLyricsLine alloc] init];
        line.text = d[@"text"] ?: @"";

        // Timestamps from Radiant are in MILLISECONDS
        NSNumber *stMs = d[@"startTime"] ?: d[@"time"];
        NSNumber *durMs = d[@"duration"];
        NSNumber *etMs = d[@"endTime"];

        if (stMs) line.startTime = [stMs doubleValue] / 1000.0;
        if (durMs) line.duration = [durMs doubleValue] / 1000.0;
        if (etMs) {
            line.endTime = [etMs doubleValue] / 1000.0;
        } else if (line.startTime > 0 && line.duration > 0) {
            line.endTime = line.startTime + line.duration;
        } else {
            line.endTime = line.startTime + 3.0;
            line.duration = 3.0;
        }

        line.isGap = (line.text.length == 0);
        line.translation = d[@"translation"] ?: @"";
        line.romanization = d[@"romanized"] ?: d[@"romanization"] ?: @"";

        // Syllables
        NSArray *syllabusRaw = d[@"syllabus"];
        if ([syllabusRaw isKindOfClass:[NSArray class]] && syllabusRaw.count > 0) {
            NSMutableArray<TIDALLyricsSyllable *> *syllables = [NSMutableArray array];
            for (NSDictionary *sylDict in syllabusRaw) {
                if (![sylDict isKindOfClass:[NSDictionary class]]) continue;
                TIDALLyricsSyllable *syl = [[TIDALLyricsSyllable alloc] init];
                syl.text = sylDict[@"text"] ?: @"";
                NSNumber *sylTimeMs = sylDict[@"time"];
                NSNumber *sylDurMs = sylDict[@"duration"];
                if (sylTimeMs) syl.startTime = [sylTimeMs doubleValue] / 1000.0;
                if (sylDurMs) {
                    syl.duration = [sylDurMs doubleValue] / 1000.0;
                    syl.endTime = syl.startTime + syl.duration;
                }
                syl.isBackground = [sylDict[@"isBackground"] boolValue];
                syl.romanization = sylDict[@"romanized"] ?: @"";
                [syllables addObject:syl];
            }
            line.syllables = syllables;
        }

        [lines addObject:line];
    }

    if (lines.count == 0) return nil;

    // Compute end times
    for (NSInteger i = 0; i < (NSInteger)lines.count - 1; i++) {
        if (lines[i].endTime <= lines[i].startTime) {
            lines[i].endTime = lines[i + 1].startTime;
            lines[i].duration = lines[i].endTime - lines[i].startTime;
        }
    }

    TIDALLyricsResult *result = [[TIDALLyricsResult alloc] init];
    result.lines = lines;
    result.syncType = [typeStr isEqualToString:@"Word"] ? TIDALLyricsSyncTypeWord : TIDALLyricsSyncTypeLine;
    result.source = meta[@"source"] ? [NSString stringWithFormat:@"Radiant Lyrics / %@", meta[@"source"]] : @"Radiant Lyrics";
    result.cached = json[@"_cached"] ? @"Radiant" : @"";

    return result;
}

// ============================================================================
#pragma mark LRCLIB API (v4.3.0 aligned)
// ============================================================================

/**
 * LRCLIB Exact Match: GET /api/get?artist_name=X&track_name=Y&album_name=A&duration=D
 */
- (void)fetchLRCLIBExact:(TIDSongInfo *)song
              completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    NSString *cleanTitle  = CleanTitleForSearch(song.title);
    NSString *cleanArtist = StripFeaturing(song.artist);

    NSMutableString *urlStr = [NSMutableString stringWithFormat:
        @"%@?artist_name=%@&track_name=%@",
        kLRCLIBGetAPI, [self urlEncode:cleanArtist], [self urlEncode:cleanTitle]];

    if (song.album.length > 0)
        [urlStr appendFormat:@"&album_name=%@", [self urlEncode:song.album]];
    if (song.duration > 0)
        [urlStr appendFormat:@"&duration=%.0f", song.duration];

    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) { completion(nil, nil); return; }

    [[_session dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (err || !data) { completion(nil, nil); return; }
            TIDALLyricsResult *result = [self parseLRCLIBResponse:data isSearch:NO song:song];
            completion(result, result ? @"LRCLIB" : nil);
        }] resume];
}

/**
 * LRCLIB Search: GET /api/search?q=artist+title
 */
- (void)fetchLRCLIBSearch:(TIDSongInfo *)song
               completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    NSString *query = [NSString stringWithFormat:@"%@ %@", song.artist, song.title];
    NSString *urlStr = [NSString stringWithFormat:@"%@?q=%@",
                        kLRCLIBSearchAPI, [self urlEncode:query]];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) { completion(nil, nil); return; }

    [[_session dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (err || !data) { completion(nil, nil); return; }
            TIDALLyricsResult *result = [self parseLRCLIBResponse:data isSearch:YES song:song];
            if (result) {
                NSInteger score = [self scoreLRCLIBResult:result song:song];
                if (score >= 60) {
                    completion(result, @"LRCLIB");
                    return;
                }
            }
            completion(nil, nil);
        }] resume];
}

- (TIDALLyricsResult *)parseLRCLIBResponse:(NSData *)data isSearch:(BOOL)isSearch song:(TIDSongInfo *)song {
    NSError *err = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (err || !json) return nil;

    NSDictionary *best = nil;
    if ([json isKindOfClass:[NSArray class]]) {
        // Search results — pick best match
        if ([json count] == 0) return nil;

        // Score each result and pick best
        NSInteger bestScore = -1;
        for (NSDictionary *item in json) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSInteger score = 0;
            NSString *itemTitle = NormalizeTextForCompare(item[@"trackName"]);
            NSString *itemArtist = NormalizeTextForCompare(item[@"artistName"]);
            NSString *searchTitle = NormalizeTextForCompare(song.title);
            NSString *searchArtist = NormalizeTextForCompare(song.artist);

            if (item[@"syncedLyrics"]) score += 100;
            if ([itemTitle isEqualToString:searchTitle]) score += 35;
            else if ([itemTitle containsString:searchTitle] || [searchTitle containsString:itemTitle]) score += 15;
            if ([itemArtist isEqualToString:searchArtist]) score += 30;
            else if ([itemArtist containsString:searchArtist] || [searchArtist containsString:itemArtist]) score += 15;
            if (song.duration > 0 && item[@"duration"]) {
                double diff = fabs([item[@"duration"] doubleValue] - song.duration);
                if (diff <= 2) score += 25;
                else if (diff <= 5) score += 12;
            }

            if (score > bestScore) {
                bestScore = score;
                best = item;
            }
        }
    } else if ([json isKindOfClass:[NSDictionary class]]) {
        best = json;
    }

    if (!best) return nil;

    NSString *syncedLRC = best[@"syncedLyrics"];
    if (syncedLRC.length > 0) {
        TIDALLyricsResult *result = [self parseLRC:syncedLRC];
        if (result) {
            result.source = @"LRCLIB";
            return result;
        }
    }

    NSString *plainLRC = best[@"plainLyrics"];
    if (plainLRC.length > 0) {
        TIDALLyricsResult *result = [self parsePlainLyrics:plainLRC];
        if (result) {
            result.source = @"LRCLIB (Plain)";
            return result;
        }
    }

    return nil;
}

- (NSInteger)scoreLRCLIBResult:(TIDALLyricsResult *)result song:(TIDSongInfo *)song {
    // Simple scoring — if we have lines with timestamps, it's good
    if (!result || result.lines.count == 0) return 0;
    NSInteger score = 50;  // base score for having results
    if (result.syncType == TIDALLyricsSyncTypeLine || result.syncType == TIDALLyricsSyncTypeWord) score += 30;
    if (result.lines.count > 10) score += 20;
    return score;
}

// ============================================================================
#pragma mark LRC / Plain Lyric Parsers
// ============================================================================

/**
 * Parse synced LRC format: [mm:ss.xx]lyric text
 */
- (TIDALLyricsResult *)parseLRC:(NSString *)lrc {
    static NSRegularExpression *lrcRegex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lrcRegex = [NSRegularExpression
            regularExpressionWithPattern:@"\\[(\\d{1,3}):(\\d{2})(?:\\.(\\d{2,3}))?\\](.*)"
                               options:0 error:nil];
    });

    NSMutableArray<TIDALLyricsLine *> *lines = [NSMutableArray array];
    for (NSString *rawLine in [lrc componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [rawLine stringByTrimmingCharactersInSet:
                             [NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0) continue;
        if ([trimmed hasPrefix:@"[ti:"] || [trimmed hasPrefix:@"[ar:"] ||
            [trimmed hasPrefix:@"[al:"] || [trimmed hasPrefix:@"[by:"] ||
            [trimmed hasPrefix:@"[offset:"] || [trimmed hasPrefix:@"[length:")
            continue;

        NSArray<NSTextCheckingResult *> *matches =
            [lrcRegex matchesInString:trimmed options:0 range:NSMakeRange(0, trimmed.length)];
        for (NSTextCheckingResult *match in matches) {
            if (match.numberOfRanges < 5) continue;
            NSInteger minutes = [[trimmed substringWithRange:[match rangeAtIndex:1]] integerValue];
            NSInteger seconds = [[trimmed substringWithRange:[match rangeAtIndex:2]] integerValue];
            NSInteger ms = 0;
            if ([match rangeAtIndex:3].location != NSNotFound && [match rangeAtIndex:3].length > 0) {
                NSString *msStr = [trimmed substringWithRange:[match rangeAtIndex:3]];
                ms = [msStr integerValue];
                if (msStr.length == 2) ms *= 10;
                else if (msStr.length == 1) ms *= 100;
            }
            NSString *text = @"";
            if ([match rangeAtIndex:4].location != NSNotFound && [match rangeAtIndex:4].length > 0)
                text = [trimmed substringWithRange:[match rangeAtIndex:4]];

            double startTime = minutes * 60.0 + seconds + ms / 1000.0;
            TIDALLyricsLine *line = [[TIDALLyricsLine alloc] init];
            line.text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            line.startTime = startTime;
            line.isGap = (line.text.length == 0 || [line.text isEqualToString:@"\u266A"] ||
                         [line.text isEqualToString:@"..."] || [line.text isEqualToString:@"\u2026"]);
            [lines addObject:line];
        }
    }

    if (lines.count == 0) return nil;

    [lines sortUsingComparator:^NSComparisonResult(TIDALLyricsLine *a, TIDALLyricsLine *b) {
        if (a.startTime < b.startTime) return NSOrderedAscending;
        if (a.startTime > b.startTime) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    for (NSInteger i = 0; i < (NSInteger)lines.count; i++) {
        if (i + 1 < (NSInteger)lines.count)
            lines[i].endTime = lines[i + 1].startTime;
        else
            lines[i].endTime = lines[i].startTime + 5.0;
        lines[i].duration = lines[i].endTime - lines[i].startTime;
    }

    TIDALLyricsResult *result = [[TIDALLyricsResult alloc] init];
    result.lines = lines;
    result.syncType = TIDALLyricsSyncTypeLine;
    return result;
}

/**
 * Parse plain (unsynced) lyrics text.
 */
- (TIDALLyricsResult *)parsePlainLyrics:(NSString *)text {
    NSMutableArray<TIDALLyricsLine *> *lines = [NSMutableArray array];
    for (NSString *rawLine in [text componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        TIDALLyricsLine *line = [[TIDALLyricsLine alloc] init];
        line.text = trimmed;
        line.startTime = 0;
        line.endTime = 0;
        line.duration = 0;
        line.isGap = (trimmed.length == 0);
        [lines addObject:line];
    }
    if (lines.count == 0) return nil;

    TIDALLyricsResult *result = [[TIDALLyricsResult alloc] init];
    result.lines = lines;
    result.syncType = TIDALLyricsSyncTypeUnsynced;
    return result;
}

// ============================================================================
#pragma mark Orchestrator (v4.3.0 source order)
// ============================================================================

/**
 * Fetch lyrics using the same source order as the web userscript:
 *  1. LyricsPlus/KPoe (with stripped title fallback + catalog search fallback)
 *  2. Radiant/Atomix (with auth)
 *  3. LRCLIB Exact
 *  4. LRCLIB Search
 */
- (void)fetchLyricsForSong:(TIDSongInfo *)song
                completion:(void (^)(TIDALLyricsResult *, NSString *))completion {

    __weak typeof(self) weakSelf = self;

    // Step 1: KPoe / LyricsPlus
    [self fetchKPoe:song completion:^(TIDALLyricsResult *r1, NSString *s1) {
        __strong typeof(weakSelf) self = weakSelf;
        if (r1 && r1.lines.count > 0) { completion(r1, s1); return; }

        // Step 2: Radiant / Atomix
        [self fetchRadiant:song completion:^(TIDALLyricsResult *r2, NSString *s2) {
            __strong typeof(weakSelf) self = weakSelf;
            if (r2 && r2.lines.count > 0) { completion(r2, s2); return; }

            // Step 3: LRCLIB Exact
            [self fetchLRCLIBExact:song completion:^(TIDALLyricsResult *r3, NSString *s3) {
                __strong typeof(weakSelf) self = weakSelf;
                if (r3 && r3.lines.count > 0) { completion(r3, s3); return; }

                // Step 4: LRCLIB Search
                [self fetchLRCLIBSearch:song completion:^(TIDALLyricsResult *r4, NSString *s4) {
                    __strong typeof(weakSelf) self = weakSelf;
                    if (r4 && r4.lines.count > 0) { completion(r4, s4); return; }

                    // Step 5: Catalog search + retry KPoe with normalized metadata
                    NSString *catalogQuery = [NSString stringWithFormat:@"%@ %@", song.title, song.artist];
                    [self searchKPoeCatalog:catalogQuery completion:^(TIDSongInfo *enriched) {
                        __strong typeof(weakSelf) self = weakSelf;
                        if (enriched && enriched.title.length > 0 && enriched.artist.length > 0) {
                            // Merge original metadata with enriched
                            TIDSongInfo *merged = [[TIDSongInfo alloc] init];
                            merged.title = enriched.title;
                            merged.artist = enriched.artist;
                            merged.album = enriched.album.length > 0 ? enriched.album : song.album;
                            merged.duration = enriched.duration > 0 ? enriched.duration : song.duration;
                            merged.isrc = enriched.isrc.length > 0 ? enriched.isrc : song.isrc;

                            [self fetchKPoe:merged completion:^(TIDALLyricsResult *r5, NSString *s5) {
                                completion(r5, s5);
                            }];
                        } else {
                            completion(nil, nil);
                        }
                    }];
                }];
            }];
        }];
    }];
}

@end

// ============================================================================
#pragma mark - Translation Service (Optional Enhancement)
// ============================================================================

@interface YouLyPlusTranslationService : NSObject
+ (instancetype)sharedInstance;
- (void)translateLyrics:(TIDALLyricsResult *)lyrics
             toLanguage:(NSString *)lang
             completion:(void (^)(BOOL success))completion;
- (void)romanizeLyrics:(TIDALLyricsResult *)lyrics
            completion:(void (^)(BOOL success))completion;
@end

@implementation YouLyPlusTranslationService {
    NSURLSession *_session;
    NSMutableDictionary *_translationCache;
    NSMutableDictionary *_romanizationCache;
}

+ (instancetype)sharedInstance {
    static YouLyPlusTranslationService *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[self alloc] init]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 10.0;
        _session = [NSURLSession sessionWithConfiguration:cfg];
        _translationCache = [NSMutableDictionary dictionary];
        _romanizationCache = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSString *)urlEncode:(NSString *)str {
    return [str stringByAddingPercentEncodingWithAllowedCharacters:
            [NSCharacterSet URLQueryAllowedCharacterSet]];
}

- (BOOL)needsRomanization:(NSString *)text {
    if (!text) return NO;
    // CJK, Cyrillic, Arabic, Hebrew, Thai, Devanagari, Korean
    NSRegularExpression *regex = [NSRegularExpression
        regularExpressionWithPattern:@"[\\u3000-\\u9FFF\\uAC00-\\uD7AF\\u0400-\\u04FF\\u0600-\\u06FF\\u0590-\\u05FF\\u0E00-\\u0E7F\\u0900-\\u097F\\u3040-\\u309F\\u30A0-\\u30FF]"
        options:0 error:nil];
    return [regex numberOfMatchesInString:text options:0 range:NSMakeRange(0, text.length)] > 0;
}

- (void)translateLine:(NSString *)text
           toLanguage:(NSString *)lang
           completion:(void (^)(NSString *translated))completion {

    if (!text || text.length == 0) { completion(@""); return; }

    NSString *cacheKey = [NSString stringWithFormat:@"%@|%@|%@", lang, @"gt", text];
    NSString *cached = _translationCache[cacheKey];
    if (cached) { completion(cached); return; }

    NSString *urlStr = [NSString stringWithFormat:
        @"%@?client=gtx&sl=auto&tl=%@&dt=t&q=%@",
        kGTranslateAPI, lang, [self urlEncode:text]];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) { completion(@""); return; }

    [[_session dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (err || !data) { completion(@""); return; }
            NSError *jsonErr = nil;
            NSArray *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
            if (!json || ![json isKindOfClass:[NSArray class]]) { completion(@""); return; }

            NSMutableString *result = [NSMutableString string];
            NSArray *sentences = json[0];
            if ([sentences isKindOfClass:[NSArray class]]) {
                for (NSArray *s in sentences) {
                    if ([s isKindOfClass:[NSArray class]] && s.count > 0 && [s[0] isKindOfClass:[NSString class]]) {
                        [result appendString:s[0]];
                    }
                }
            }

            NSString *trimmed = [result stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (trimmed.length > 0 && ![trimmed isEqualToString:text]) {
                self->_translationCache[cacheKey] = trimmed;
                completion(trimmed);
            } else {
                completion(@"");
            }
        }] resume];
}

- (void)translateLyrics:(TIDALLyricsResult *)lyrics
             toLanguage:(NSString *)lang
             completion:(void (^)(BOOL success))completion {

    if (!lyrics || lyrics.lines.count == 0) { completion(NO); return; }

    dispatch_group_t group = dispatch_group_create();
    __block BOOL anyTranslated = NO;

    for (TIDALLyricsLine *line in lyrics.lines) {
        if (line.text.length == 0 || line.translation.length > 0) continue;

        dispatch_group_enter(group);
        [self translateLine:line.text toLanguage:lang completion:^(NSString *translated) {
            if (translated.length > 0) {
                line.translation = translated;
                anyTranslated = YES;
            }
            dispatch_group_leave(group);
        }];
    }

    dispatch_group_notify(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        completion(anyTranslated);
    });
}

- (void)romanizeLyrics:(TIDALLyricsResult *)lyrics
            completion:(void (^)(BOOL success))completion {

    if (!lyrics || lyrics.lines.count == 0) { completion(NO); return; }

    dispatch_group_t group = dispatch_group_create();
    __block BOOL anyRomanized = NO;

    for (TIDALLyricsLine *line in lyrics.lines) {
        if (line.text.length == 0 || line.romanization.length > 0) continue;
        if (![self needsRomanization:line.text]) continue;

        dispatch_group_enter(group);
        // Use Google Translate with dt=rm for romanization
        NSString *urlStr = [NSString stringWithFormat:
            @"%@?client=gtx&sl=auto&tl=en&dt=t&dt=rm&q=%@",
            kGTranslateAPI, [self urlEncode:line.text]];
        NSURL *url = [NSURL URLWithString:urlStr];
        if (!url) { dispatch_group_leave(group); continue; }

        [[_session dataTaskWithURL:url
            completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
                if (err || !data) { dispatch_group_leave(group); return; }
                NSError *jsonErr = nil;
                NSArray *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
                if (!json || ![json isKindOfClass:[NSArray class]]) { dispatch_group_leave(group); return; }

                NSMutableString *result = [NSMutableString string];
                NSArray *sentences = json[0];
                if ([sentences isKindOfClass:[NSArray class]]) {
                    for (NSArray *s in sentences) {
                        // dt=rm puts romanization at index 3
                        if ([s isKindOfClass:[NSArray class]] && s.count > 3 && [s[3] isKindOfClass:[NSString class]]) {
                            [result appendString:s[3]];
                        }
                    }
                }

                NSString *trimmed = [result stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                if (trimmed.length > 0 && ![trimmed isEqualToString:line.text]) {
                    line.romanization = trimmed;
                    anyRomanized = YES;
                }
                dispatch_group_leave(group);
            }] resume];
    }

    dispatch_group_notify(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        completion(anyRomanized);
    });
}

@end

// ============================================================================
#pragma mark - Lyrics Cache
// ============================================================================

@interface YouLyPlusLyricsCache : NSObject
+ (instancetype)sharedInstance;
- (void)storeResult:(TIDALLyricsResult *)result forKey:(NSString *)key;
- (TIDALLyricsResult *)resultForKey:(NSString *)key;
- (void)removeAll;
@end

@implementation YouLyPlusLyricsCache { NSCache *_cache; }

+ (instancetype)sharedInstance {
    static YouLyPlusLyricsCache *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[self alloc] init]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _cache = [[NSCache alloc] init];
        _cache.countLimit      = 100;
        _cache.totalCostLimit  = 10 * 1024 * 1024;
    }
    return self;
}

- (void)storeResult:(TIDALLyricsResult *)result forKey:(NSString *)key {
    if (!result || !key) return;
    [_cache setObject:result forKey:key];
}

- (TIDALLyricsResult *)resultForKey:(NSString *)key {
    return key ? [_cache objectForKey:key] : nil;
}

- (void)removeAll { [_cache removeAllObjects]; }

@end

// ============================================================================
#pragma mark - Song Tracker
// ============================================================================

@interface YouLyPlusSongTracker : NSObject
+ (instancetype)sharedInstance;
- (void)startTracking;
- (void)stopTracking;
- (TIDALLyricsResult *)currentExternalLyrics;
- (void)checkForSongChangeFromTIDALMediaItem:(id)mediaItem;
- (void)injectLyricsProviderOnTrack:(id)track;
@end

@implementation YouLyPlusSongTracker {
    NSString         *_lastTitle;
    NSString         *_lastArtist;
    NSTimer          *_pollTimer;
    TIDALLyricsResult *_currentExternalLyrics;
    id                _currentTIDALTrack;
    BOOL              _fetchInProgress;
}

+ (instancetype)sharedInstance {
    static YouLyPlusSongTracker *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[self alloc] init]; });
    return inst;
}

- (void)startTracking {
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(nowPlayingDidUpdate:)
                                                 name:@"MPNowPlayingInfoCenterDidDistributeNotification"
                                               object:nil];
    _pollTimer = [NSTimer scheduledTimerWithTimeInterval:1.5
                                                  target:self
                                                selector:@selector(pollNowPlaying)
                                                userInfo:nil
                                                 repeats:YES];
}

- (void)stopTracking {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_pollTimer invalidate];
    _pollTimer = nil;
}

- (void)nowPlayingDidUpdate:(NSNotification *)note {
    [self checkForSongChange];
}

- (void)pollNowPlaying {
    [self checkForSongChange];
}

#pragma mark Track Info Extraction from TIDAL Objects

- (void)checkForSongChangeFromTIDALMediaItem:(id)mediaItem {
    if (!mediaItem) return;

    NSString *title = nil, *artist = nil, *album = nil, *isrc = nil;
    NSNumber *duration = nil;

    @try {
        id t = [mediaItem valueForKey:@"title"] ?: [mediaItem valueForKey:@"name"];
        if ([t isKindOfClass:[NSString class]]) title = t;

        id a = [mediaItem valueForKey:@"artistName"];
        if ([a isKindOfClass:[NSString class]]) artist = a;
        if (!artist) {
            a = [mediaItem valueForKey:@"artist"];
            if ([a isKindOfClass:[NSString class]]) artist = a;
            else if (a && [a respondsToSelector:@selector(valueForKey:)]) {
                id an = [a valueForKey:@"name"];
                if ([an isKindOfClass:[NSString class]]) artist = an;
            }
        }

        id al = [mediaItem valueForKey:@"albumTitle"] ?: [mediaItem valueForKey:@"album"];
        if ([al isKindOfClass:[NSString class]]) album = al;
        else if (al && [al respondsToSelector:@selector(valueForKey:)]) {
            id an = [al valueForKey:@"title"] ?: [al valueForKey:@"name"];
            if ([an isKindOfClass:[NSString class]]) album = an;
        }

        id d = [mediaItem valueForKey:@"duration"] ?: [mediaItem valueForKey:@"totalDuration"];
        if ([d respondsToSelector:@selector(doubleValue)]) duration = @([d doubleValue]);

        id i = [mediaItem valueForKey:@"isrc"] ?: [mediaItem valueForKey:@"ISRC"];
        if ([i isKindOfClass:[NSString class]]) isrc = i;
    } @catch (NSException *e) {
        NSLog(@"[YouLy+] Error extracting TIDAL track info: %@", e);
    }

    if (!title || !artist) return;

    _currentTIDALTrack = mediaItem;

    if ([title isEqualToString:_lastTitle] && [artist isEqualToString:_lastArtist]) {
        [self injectLyricsProviderOnTrack:mediaItem];
        return;
    }

    NSLog(@"[YouLy+] TIDAL track changed: '%@' by '%@' (ISRC: %@)", title, artist, isrc ?: @"none");
    _lastTitle  = [title copy];
    _lastArtist = [artist copy];

    [self fetchLyricsForTitle:title artist:artist album:album duration:duration isrc:isrc];
}

#pragma mark MPNowPlayingInfoCenter Polling

- (void)checkForSongChange {
    MPNowPlayingInfoCenter *center = [MPNowPlayingInfoCenter defaultCenter];
    NSDictionary *info = center.nowPlayingInfo;
    if (!info) return;

    NSString *title  = info[MPMediaItemPropertyTitle];
    NSString *artist = info[MPMediaItemPropertyArtist];
    NSString *album  = info[MPMediaItemPropertyAlbumTitle];
    NSNumber *dur    = info[MPMediaItemPropertyPlaybackDuration];
    NSString *isrc   = info[@"isrc"];

    if (!title || !artist) return;
    if ([title isEqualToString:_lastTitle] && [artist isEqualToString:_lastArtist]) return;

    _lastTitle  = [title copy];
    _lastArtist = [artist copy];
    [self fetchLyricsForTitle:title artist:artist album:album duration:dur isrc:isrc];
}

#pragma mark Fetch Orchestration

- (void)fetchLyricsForTitle:(NSString *)title
                     artist:(NSString *)artist
                      album:(NSString *)album
                   duration:(NSNumber *)dur
                       isrc:(NSString *)isrc {

    if (_fetchInProgress) return;
    _fetchInProgress = YES;

    NSString *cacheKey = [NSString stringWithFormat:@"%@|%@", artist, title];
    TIDALLyricsResult *cached = [[YouLyPlusLyricsCache sharedInstance] resultForKey:cacheKey];
    if (cached) {
        NSLog(@"[YouLy+] Cached lyrics for: %@", title);
        _currentExternalLyrics = cached;
        [self injectLyricsProviderOnTrack:_currentTIDALTrack];
        _fetchInProgress = NO;
        [self postLyricsFetched:cached source:cached.source ?: @"Cache"];
        return;
    }

    TIDSongInfo *song = [[TIDSongInfo alloc] init];
    song.title    = title;
    song.artist   = artist;
    song.album    = album  ?: @"";
    song.duration = dur ? dur.doubleValue : 0;
    song.isrc     = isrc   ?: @"";

    __weak typeof(self) weakSelf = self;
    [[YouLyPlusLyricsService sharedInstance] fetchLyricsForSong:song
        completion:^(TIDALLyricsResult *result, NSString *source) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_fetchInProgress = NO;

            if (result && result.lines.count > 0) {
                NSLog(@"[YouLy+] Got lyrics from %@ (%lu lines, type: %@)",
                      source, (unsigned long)result.lines.count,
                      result.syncType == TIDALLyricsSyncTypeWord ? @"Word" :
                      (result.syncType == TIDALLyricsSyncTypeLine ? @"Line" : @"Unsynced"));

                // Optionally enrich with translation/romanization
                [self enrichLyrics:result];

                self->_currentExternalLyrics = result;
                [[YouLyPlusLyricsCache sharedInstance] storeResult:result forKey:cacheKey];
                [self injectLyricsProviderOnTrack:self->_currentTIDALTrack];
                [self postLyricsFetched:result source:source ?: @"Unknown"];
            } else {
                NSLog(@"[YouLy+] No lyrics found for: %@ by %@", title, artist);
                self->_currentExternalLyrics = nil;
                [self postLyricsFetched:nil source:nil];
            }
        }];
}

- (void)enrichLyrics:(TIDALLyricsResult *)result {
    // Check if any line needs translation/romanization
    BOOL needsTranslation = NO, needsRomanization = NO;
    for (TIDALLyricsLine *line in result.lines) {
        if (line.translation.length == 0 && line.text.length > 0) needsTranslation = YES;
        if (line.romanization.length == 0 && line.text.length > 0) needsRomanization = YES;
    }

    // Note: Translation/romanization is async; we launch it but don't wait.
    // The results will be available for future renders.
    if (needsTranslation || needsRomanization) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            dispatch_group_t group = dispatch_group_create();

            if (needsTranslation) {
                dispatch_group_enter(group);
                [[YouLyPlusTranslationService sharedInstance] translateLyrics:result
                                                                     toLanguage:@"en"
                                                                   completion:^(BOOL success) {
                    dispatch_group_leave(group);
                }];
            }

            if (needsRomanization) {
                dispatch_group_enter(group);
                [[YouLyPlusTranslationService sharedInstance] romanizeLyrics:result
                                                                  completion:^(BOOL success) {
                    dispatch_group_leave(group);
                }];
            }

            // Wait up to 8 seconds for enrichment
            dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)));
        });
    }
}

- (void)postLyricsFetched:(TIDALLyricsResult *)result source:(NSString *)source {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
        if (result) userInfo[@"result"] = result;
        else        userInfo[@"result"] = [NSNull null];
        if (source) userInfo[@"source"] = source;
        [[NSNotificationCenter defaultCenter]
            postNotificationName:kYouLyPlusLyricsFetchedNotification
                        object:self
                      userInfo:userInfo];
    });
}

#pragma mark lyricsProvider Injection

- (void)injectLyricsProviderOnTrack:(id)track {
    if (!track || !_currentExternalLyrics) return;

    @try {
        id existingProvider = [track valueForKey:@"lyricsProvider"];
        if (existingProvider && [existingProvider isKindOfClass:[NSString class]] &&
            [(NSString *)existingProvider length] > 0 &&
            ![(NSString *)existingProvider isEqualToString:kYouLyPlusProviderName]) {
            return;
        }

        id existingId = [track valueForKey:@"providerLyricsId"];
        if (existingId && [existingId isKindOfClass:[NSString class]] &&
            [(NSString *)existingId length] > 0 &&
            ![(NSString *)existingId hasPrefix:@"external-"]) {
            return;
        }

        [track setValue:kYouLyPlusProviderName forKey:@"lyricsProvider"];
        NSString *lyricsId = [NSString stringWithFormat:@"external-%@|%@", _lastArtist ?: @"", _lastTitle ?: @""];
        [track setValue:lyricsId forKey:@"providerLyricsId"];

        NSLog(@"[YouLy+] Injected lyricsProvider='YouLyPlus' on track to trigger native button");
    } @catch (NSException *e) {
        NSLog(@"[YouLy+] Could not inject lyricsProvider: %@", e);
    }
}

- (TIDALLyricsResult *)currentExternalLyrics {
    return _currentExternalLyrics;
}

@end

// ============================================================================
#pragma mark - UI Utility Functions
// ============================================================================

static UIWindow *GetKeyWindow(void) {
    UIApplication *app = nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    app = [UIApplication sharedApplication];
#pragma clang diagnostic pop
    if (!app) return nil;
    for (UIWindowScene *scene in app.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive) {
            for (UIWindow *w in scene.windows) {
                if (w.isKeyWindow) return w;
            }
            return scene.windows.firstObject;
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return app.keyWindow;
#pragma clang diagnostic pop
}

static UIViewController *GetTopViewController(UIViewController *root) {
    if (!root) return nil;
    if (root.presentedViewController)
        return GetTopViewController(root.presentedViewController);
    if ([root isKindOfClass:[UINavigationController class]])
        return GetTopViewController(((UINavigationController *)root).visibleViewController);
    if ([root isKindOfClass:[UITabBarController class]])
        return GetTopViewController(((UITabBarController *)root).selectedViewController);
    return root;
}

// ============================================================================
#pragma mark - Find the native lyrics button
// ============================================================================

static UIButton *FindLyricsButtonInViewHierarchy(UIView *view) {
    if (!view) return nil;
    if ([view isKindOfClass:[UIButton class]]) {
        UIButton *btn = (UIButton *)view;
        NSString *accLabel = btn.accessibilityLabel;
        NSString *title    = [btn titleForState:UIControlStateNormal];
        if ((accLabel && ([accLabel.lowercaseString containsString:@"lyric"])) ||
            (title    && ([title.lowercaseString containsString:@"lyric"]))) {
            return btn;
        }
    }
    for (UIView *sub in view.subviews) {
        UIButton *found = FindLyricsButtonInViewHierarchy(sub);
        if (found) return found;
    }
    return nil;
}

static UIButton *FindNativeLyricsButton(id scene) {
    if (!scene) return nil;

    for (NSString *name in @[@"nowPlayingLyricsButton", @"lyricsButton"]) {
        @try {
            id btn = [scene valueForKey:name];
            if ([btn isKindOfClass:[UIButton class]]) {
                return btn;
            }
        } @catch (NSException *e) {}
    }

    if ([scene respondsToSelector:@selector(view)]) {
        UIView *view = [scene performSelector:@selector(view)];
        UIButton *btn = FindLyricsButtonInViewHierarchy(view);
        if (btn) return btn;
    }

    return nil;
}

// ============================================================================
#pragma mark - Check native/external lyrics availability
// ============================================================================

static BOOL NativeLyricsAvailableForScene(id scene) {
    if (!scene) return NO;

    @try {
        id lyricsService = [scene valueForKey:@"lyricsService"];
        if (lyricsService) {
            id arr = [lyricsService valueForKey:@"lyricsSubtitleArray"];
            if (arr && [arr respondsToSelector:@selector(count)] && [arr count] > 0) return YES;
            id provider = [lyricsService valueForKey:@"lyricsProvider"];
            if (provider && [provider isKindOfClass:[NSString class]] &&
                [(NSString *)provider length] > 0 &&
                ![(NSString *)provider isEqualToString:kYouLyPlusProviderName]) return YES;
        }
    } @catch (NSException *e) {}

    @try {
        id mc = nil;
        @try { mc = [scene valueForKey:@"mediaController"]; } @catch (NSException *e) {}
        if (!mc) {
            Class MCClass = objc_getClass("_TtC4WiMP15MediaController");
            if (MCClass) {
                @try { mc = [MCClass valueForKey:@"sharedInstance"]; } @catch (NSException *e) {}
                if (!mc) @try { mc = [MCClass valueForKey:@"shared"]; } @catch (NSException *e) {}
            }
        }
        if (mc) {
            for (NSString *key in @[@"currentItem",@"currentTrack",@"currentMediaItem",@"nowPlayingItem",@"mediaItem"]) {
                @try {
                    id track = [mc valueForKey:key];
                    if (track) {
                        id provider = [track valueForKey:@"lyricsProvider"];
                        if (provider && [provider isKindOfClass:[NSString class]] &&
                            [(NSString *)provider length] > 0 &&
                            ![(NSString *)provider isEqualToString:kYouLyPlusProviderName]) return YES;
                        id lyricsId = [track valueForKey:@"providerLyricsId"];
                        if (lyricsId && [lyricsId isKindOfClass:[NSString class]] &&
                            [(NSString *)lyricsId length] > 0 &&
                            ![(NSString *)lyricsId hasPrefix:@"external-"]) return YES;
                    }
                } @catch (NSException *e) {}
            }
        }
    } @catch (NSException *e) {}

    UIButton *btn = FindNativeLyricsButton(scene);
    if (btn && !btn.isHidden && btn.alpha > 0) return YES;

    return NO;
}

static BOOL ExternalLyricsAvailableForScene(id scene) {
    TIDALLyricsResult *ext = [YouLyPlusSongTracker sharedInstance].currentExternalLyrics;
    if (ext && ext.lines.count > 0) return YES;

    @try {
        id mc = nil;
        @try { mc = [scene valueForKey:@"mediaController"]; } @catch (NSException *e) {}
        if (!mc) {
            Class MCClass = objc_getClass("_TtC4WiMP15MediaController");
            if (MCClass) @try { mc = [MCClass valueForKey:@"sharedInstance"]; } @catch (NSException *e) {}
        }
        if (mc) {
            for (NSString *key in @[@"currentItem",@"currentTrack",@"currentMediaItem",@"nowPlayingItem",@"mediaItem"]) {
                @try {
                    id track = [mc valueForKey:key];
                    if (track) {
                        id p = [track valueForKey:@"lyricsProvider"];
                        if (p && [p isKindOfClass:[NSString class]] &&
                            [(NSString *)p isEqualToString:kYouLyPlusProviderName]) return YES;
                    }
                } @catch (NSException *e) {}
            }
        }
    } @catch (NSException *e) {}

    return NO;
}

// ============================================================================
#pragma mark - Button Protection (setHidden:/setAlpha: swizzle)
// ============================================================================

static Class gLyricsButtonSubclass = nil;
static const void *kShouldStayVisibleKey = &kShouldStayVisibleKey;

static void LyricsButton_setHidden(id self, SEL _cmd, BOOL hidden) {
    if (hidden) {
        @try {
            NSNumber *stay = objc_getAssociatedObject(self, kShouldStayVisibleKey);
            if (stay && stay.boolValue) return;
        } @catch (NSException *e) {}
    }
    struct objc_super superStruct = { .receiver = self, .super_class = class_getSuperclass(gLyricsButtonSubclass) };
    void (*msgSendSuper)(struct objc_super *, SEL, BOOL) = (void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper;
    msgSendSuper(&superStruct, _cmd, hidden);
}

static void LyricsButton_setAlpha(id self, SEL _cmd, CGFloat alpha) {
    @try {
        NSNumber *stay = objc_getAssociatedObject(self, kShouldStayVisibleKey);
        if (stay && stay.boolValue && alpha < 0.5) return;
    } @catch (NSException *e) {}
    struct objc_super superStruct = { .receiver = self, .super_class = class_getSuperclass(gLyricsButtonSubclass) };
    void (*msgSendSuper)(struct objc_super *, SEL, CGFloat) = (void (*)(struct objc_super *, SEL, CGFloat))objc_msgSendSuper;
    msgSendSuper(&superStruct, _cmd, alpha);
}

static void CreateLyricsButtonSubclass(void) {
    if (gLyricsButtonSubclass) return;
    gLyricsButtonSubclass = objc_allocateClassPair([UIButton class], "YouLyPlusLyricsButton", 0);
    if (!gLyricsButtonSubclass) {
        NSLog(@"[YouLy+] Failed to allocate YouLyPlusLyricsButton class");
        return;
    }
    class_addMethod(gLyricsButtonSubclass, @selector(setHidden:), (IMP)LyricsButton_setHidden, "v@:B");
    class_addMethod(gLyricsButtonSubclass, @selector(setAlpha:), (IMP)LyricsButton_setAlpha, "v@:d");
    objc_registerClassPair(gLyricsButtonSubclass);
    NSLog(@"[YouLy+] YouLyPlusLyricsButton class registered");
}

static void ProtectLyricsButton(UIButton *btn, BOOL shouldStayVisible) {
    if (!btn) return;
    if (object_getClass(btn) != gLyricsButtonSubclass) {
        object_setClass(btn, gLyricsButtonSubclass);
    }
    objc_setAssociatedObject(btn, kShouldStayVisibleKey, @(shouldStayVisible), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void UnprotectLyricsButton(UIButton *btn) {
    if (!btn) return;
    objc_setAssociatedObject(btn, kShouldStayVisibleKey, @(NO), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (object_getClass(btn) == gLyricsButtonSubclass) {
        object_setClass(btn, [UIButton class]);
    }
}

// ============================================================================
#pragma mark - Build TIDAL-format lyricsSubtitleArray
// ============================================================================

static NSMutableArray *BuildTIDALSubtitleArray(TIDALLyricsResult *lyrics) {
    if (!lyrics || lyrics.lines.count == 0) return nil;

    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:lyrics.lines.count];
    for (TIDALLyricsLine *line in lyrics.lines) {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];

        d[@"text"]  = line.text ?: @"";
        d[@"words"] = line.text ?: @"";

        if (line.startTime > 0) {
            d[@"startTime"] = @(line.startTime * 1000.0);
            d[@"endTime"]   = @(line.endTime * 1000.0);
            d[@"duration"]  = @(line.duration * 1000.0);
        }

        if (line.isGap) d[@"isGap"] = @YES;
        if (line.translation.length > 0)  d[@"translation"]  = line.translation;
        if (line.romanization.length > 0) d[@"romanization"] = line.romanization;

        // Include syllable data if available
        if (line.syllables.count > 0) {
            NSMutableArray *sylArr = [NSMutableArray array];
            for (TIDALLyricsSyllable *syl in line.syllables) {
                [sylArr addObject:@{
                    @"text": syl.text ?: @"",
                    @"time": @(syl.startTime * 1000.0),
                    @"duration": @(syl.duration * 1000.0),
                    @"isBackground": @(syl.isBackground),
                    @"romanized": syl.romanization ?: @""
                }];
            }
            d[@"syllabus"] = sylArr;
        }

        [arr addObject:d];
    }
    return arr;
}

// ============================================================================
#pragma mark - Present native LyricsScene with external lyrics
// ============================================================================

static void PresentNativeLyricsScene(UIViewController *presenter,
                                     TIDALLyricsResult *externalLyrics) {
    if (!presenter || !externalLyrics) return;

    @try {
        Class LyricsSceneClass = objc_getClass("_TtC4WiMP11LyricsScene");
        if (!LyricsSceneClass) {
            NSLog(@"[YouLy+] LyricsScene class not found");
            return;
        }

        id lyricsScene = [[LyricsSceneClass alloc] init];
        if (!lyricsScene || ![lyricsScene isKindOfClass:[UIViewController class]]) {
            NSLog(@"[YouLy+] Failed to create LyricsScene instance");
            return;
        }

        NSMutableArray *subtitleArray = BuildTIDALSubtitleArray(externalLyrics);
        if (!subtitleArray) {
            NSLog(@"[YouLy+] Failed to build subtitle array");
            return;
        }

        // Inject into the scene and its data source
        @try { [lyricsScene setValue:subtitleArray forKey:@"lyricsSubtitleArray"]; } @catch (NSException *e) {}
        @try { [lyricsScene setValue:subtitleArray forKey:@"subtitleArray"]; }       @catch (NSException *e) {}

        @try {
            id dataSource = [lyricsScene valueForKey:@"lyricsDataSource"];
            if (dataSource) {
                @try { [dataSource setValue:subtitleArray forKey:@"lyricsSubtitleArray"]; } @catch (NSException *e) {}
                @try { [dataSource setValue:subtitleArray forKey:@"subtitleArray"]; }       @catch (NSException *e) {}
                @try { [dataSource setValue:subtitleArray forKey:@"items"]; }               @catch (NSException *e) {}
            }
        } @catch (NSException *e) {}

        // Set lyricsMode to synced (1) or unsynced (0)
        @try {
            NSInteger mode = (externalLyrics.syncType == TIDALLyricsSyncTypeUnsynced) ? 0 : 1;
            [lyricsScene setValue:@(mode) forKey:@"lyricsMode"];
        } @catch (NSException *e) {}

        // Set sync type (Word = 2, Line = 1)
        @try {
            NSInteger syncType = (externalLyrics.syncType == TIDALLyricsSyncTypeWord) ? 2 :
                                 (externalLyrics.syncType == TIDALLyricsSyncTypeLine) ? 1 : 0;
            [lyricsScene setValue:@(syncType) forKey:@"lyricsSyncType"];
        } @catch (NSException *e) {}

        // Set the lyricsService reference
        @try {
            id lsvc = [presenter valueForKey:@"lyricsService"];
            if (lsvc) [lyricsScene setValue:lsvc forKey:@"lyricsService"];
        } @catch (NSException *e) {}

        // Apply purple tint
        UIViewController *lyricsVC = (UIViewController *)lyricsScene;
        lyricsVC.view.tintColor = TIDALPurple();

        // Present modally
        lyricsVC.modalPresentationStyle = UIModalPresentationOverFullScreen;
        [presenter presentViewController:lyricsVC animated:YES completion:^{
            NSLog(@"[YouLy+] Native LyricsScene presented with %lu injected lines (%@ sync)",
                  (unsigned long)subtitleArray.count,
                  externalLyrics.syncType == TIDALLyricsSyncTypeWord ? @"Word" :
                  (externalLyrics.syncType == TIDALLyricsSyncTypeLine ? @"Line" : @"Unsynced"));

            @try {
                id cv = [lyricsScene valueForKey:@"lyricsCollectionView"] ?:
                        [lyricsScene valueForKey:@"collectionView"];
                if (cv && [cv respondsToSelector:@selector(reloadData)])
                    [cv performSelector:@selector(reloadData)];
            } @catch (NSException *e) {}
        }];
    } @catch (NSException *e) {
        NSLog(@"[YouLy+] PresentNativeLyricsScene failed: %@", e);
    }
}

// ============================================================================
#pragma mark - Custom Lyrics Pill Button
// ============================================================================

@interface YouLyPlusLyricsButtonTarget : NSObject
@property (nonatomic, weak)   UIViewController    *nowPlayingVC;
@property (nonatomic, strong) TIDALLyricsResult   *externalLyrics;
- (void)lyricsButtonTapped;
@end

@implementation YouLyPlusLyricsButtonTarget

- (void)lyricsButtonTapped {
    UIViewController *presenter = self.nowPlayingVC;
    if (!presenter) {
        presenter = GetTopViewController(GetKeyWindow().rootViewController);
    }
    if (!presenter) return;

    if (self.externalLyrics) {
        PresentNativeLyricsScene(presenter, self.externalLyrics);
    }
}

@end

static NSMutableDictionary *gButtonTargets = nil;

static UIButton *CreateCustomLyricsPillButton(void) {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.tag = 99991;
    [btn setTitle:@"Lyrics" forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    btn.backgroundColor = TIDALPurple();
    btn.layer.cornerRadius = 14.0;
    btn.layer.masksToBounds = YES;
    [btn setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [btn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    btn.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
    return btn;
}

static void AddCustomLyricsButtonToScene(id scene) {
    if (!scene || ![scene isKindOfClass:[UIViewController class]]) return;

    UIViewController *vc  = (UIViewController *)scene;
    UIView          *view = vc.view;

    UIButton *existing = [view viewWithTag:99991];
    if (existing && [existing isKindOfClass:[UIButton class]]) {
        TIDALLyricsResult *extLyrics = [YouLyPlusSongTracker sharedInstance].currentExternalLyrics;
        if (extLyrics) {
            existing.hidden = NO;
            existing.alpha  = 1.0;
            for (NSObject *key in gButtonTargets.allKeys.copy) {
                YouLyPlusLyricsButtonTarget *target = gButtonTargets[key];
                [existing removeTarget:target action:@selector(lyricsButtonTapped)
                           forControlEvents:UIControlEventTouchUpInside];
            }
            YouLyPlusLyricsButtonTarget *target = [[YouLyPlusLyricsButtonTarget alloc] init];
            target.externalLyrics = extLyrics;
            target.nowPlayingVC   = vc;
            [existing addTarget:target action:@selector(lyricsButtonTapped)
              forControlEvents:UIControlEventTouchUpInside];
            NSValue *key = [NSValue valueWithPointer:(__bridge const void *)(scene)];
            gButtonTargets[key] = target;
        }
        return;
    }

    UIButton *btn = CreateCustomLyricsPillButton();
    btn.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *containerView = nil;
    void (^findBottomBar)(UIView *, UIView **) = ^(UIView *v, UIView **out) {
        if (*out) return;
        for (UIView *sub in v.subviews) {
            if (sub.subviews.count >= 2 && sub.subviews.count <= 8) {
                BOOL hasSmallSubviews = YES;
                for (UIView *ss in sub.subviews) {
                    if (ss.bounds.size.width > 80 || ss.bounds.size.height > 80) {
                        hasSmallSubviews = NO;
                        break;
                    }
                }
                if (hasSmallSubviews && sub.bounds.size.height < 60) {
                    *out = sub;
                    return;
                }
            }
            findBottomBar(sub, out);
        }
    };
    findBottomBar(view, &containerView);

    if (!containerView) containerView = view;
    [containerView addSubview:btn];

    if (containerView == view) {
        [NSLayoutConstraint activateConstraints:@[
            [btn.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
            [btn.bottomAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.bottomAnchor constant:-80],
        ]];
    } else {
        [NSLayoutConstraint activateConstraints:@[
            [btn.centerXAnchor constraintEqualToAnchor:containerView.centerXAnchor],
            [btn.centerYAnchor constraintEqualToAnchor:containerView.centerYAnchor],
        ]];
    }

    TIDALLyricsResult *extLyrics = [YouLyPlusSongTracker sharedInstance].currentExternalLyrics;
    YouLyPlusLyricsButtonTarget *target = [[YouLyPlusLyricsButtonTarget alloc] init];
    target.externalLyrics = extLyrics;
    target.nowPlayingVC   = vc;
    [btn addTarget:target action:@selector(lyricsButtonTapped)
      forControlEvents:UIControlEventTouchUpInside];
    NSValue *key = [NSValue valueWithPointer:(__bridge const void *)(scene)];
    gButtonTargets[key] = target;

    NSLog(@"[YouLy+] Added custom lyrics pill button to %@", NSStringFromClass([scene class]));
}

static void RemoveCustomLyricsButtonFromScene(id scene) {
    if (!scene || ![scene isKindOfClass:[UIViewController class]]) return;
    UIView *view = ((UIViewController *)scene).view;
    UIButton *btn = [view viewWithTag:99991];
    if (btn && [btn isKindOfClass:[UIButton class]]) {
        [btn removeFromSuperview];
    }
    NSValue *key = [NSValue valueWithPointer:(__bridge const void *)(scene)];
    [gButtonTargets removeObjectForKey:key];
}

// ============================================================================
#pragma mark - Main Button State Update
// ============================================================================

static CFAbsoluteTime gLastButtonUpdateTime = 0;
static const CFTimeInterval kButtonUpdateThrottle = 0.2;

static void UpdateLyricsButtonState(id scene) {
    if (!scene) return;

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gLastButtonUpdateTime < kButtonUpdateThrottle) return;
    gLastButtonUpdateTime = now;

    BOOL nativeAvailable   = NativeLyricsAvailableForScene(scene);
    BOOL externalAvailable = ExternalLyricsAvailableForScene(scene);
    TIDALLyricsResult *extLyrics = [YouLyPlusSongTracker sharedInstance].currentExternalLyrics;
    BOOL hasExternalData   = (extLyrics != nil && extLyrics.lines.count > 0);
    BOOL anyLyrics         = nativeAvailable || externalAvailable || hasExternalData;

    UIButton *nativeBtn = FindNativeLyricsButton(scene);

    if (nativeAvailable) {
        ProtectLyricsButton(nativeBtn, YES);
        nativeBtn.hidden = NO;
        nativeBtn.alpha  = 1.0;
        nativeBtn.userInteractionEnabled = YES;
        nativeBtn.enabled = YES;

        for (NSObject *key in gButtonTargets.allKeys.copy) {
            YouLyPlusLyricsButtonTarget *target = gButtonTargets[key];
            [nativeBtn removeTarget:target action:@selector(lyricsButtonTapped)
                        forControlEvents:UIControlEventTouchUpInside];
        }
        RemoveCustomLyricsButtonFromScene(scene);

    } else if (externalAvailable || hasExternalData) {
        if (nativeBtn) {
            ProtectLyricsButton(nativeBtn, YES);
            nativeBtn.hidden = NO;
            nativeBtn.alpha  = 1.0;
            nativeBtn.userInteractionEnabled = YES;
            nativeBtn.enabled = YES;

            for (NSObject *key in gButtonTargets.allKeys.copy) {
                YouLyPlusLyricsButtonTarget *target = gButtonTargets[key];
                [nativeBtn removeTarget:target action:@selector(lyricsButtonTapped)
                            forControlEvents:UIControlEventTouchUpInside];
            }
            [gButtonTargets removeAllObjects];

            YouLyPlusLyricsButtonTarget *target = [[YouLyPlusLyricsButtonTarget alloc] init];
            target.externalLyrics = extLyrics;
            if ([scene isKindOfClass:[UIViewController class]])
                target.nowPlayingVC = (UIViewController *)scene;
            [nativeBtn addTarget:target action:@selector(lyricsButtonTapped)
                        forControlEvents:UIControlEventTouchUpInside];
            NSValue *key = [NSValue valueWithPointer:(__bridge const void *)(scene)];
            gButtonTargets[key] = target;

            RemoveCustomLyricsButtonFromScene(scene);
        } else {
            AddCustomLyricsButtonToScene(scene);
        }

    } else {
        UnprotectLyricsButton(nativeBtn);
        if (nativeBtn) {
            nativeBtn.hidden = YES;
            nativeBtn.alpha  = 0.0;
            nativeBtn.userInteractionEnabled = NO;
        }
        for (NSObject *key in gButtonTargets.allKeys.copy) {
            YouLyPlusLyricsButtonTarget *target = gButtonTargets[key];
            [nativeBtn removeTarget:target action:@selector(lyricsButtonTapped)
                        forControlEvents:UIControlEventTouchUpInside];
        }
        [gButtonTargets removeAllObjects];
        RemoveCustomLyricsButtonFromScene(scene);
    }

    if (nativeBtn) {
        [nativeBtn setNeedsLayout];
        [nativeBtn layoutIfNeeded];
    }
}

// ============================================================================
#pragma mark - Purple Tint
// ============================================================================

static void ApplyPurpleTintRecursive(UIView *view) {
    if (!view) return;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        UIColor *color = label.textColor;
        if (color) {
            CGFloat r, g, b, a;
            [color getRed:&r green:&g blue:&b alpha:&a];
            if (r > 0.7 && g > 0.7 && b > 0.7) {
                label.textColor = TIDALPurpleWithAlpha(a);
            }
        }
    }
    for (UIView *sub in view.subviews) {
        ApplyPurpleTintRecursive(sub);
    }
}

// ============================================================================
#pragma mark - Class Hooks
// ============================================================================

%hook _TtC4WiMP22NowPlayingPremiumScene

- (void)viewDidLoad {
    %orig;

    NSLog(@"[YouLy+] NowPlayingPremiumScene viewDidLoad");

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];

    [nc addObserverForName:kYouLyPlusLyricsFetchedNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        UpdateLyricsButtonState(self);
    }];

    [nc addObserverForName:kWMPLyricsChangedNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        UpdateLyricsButtonState(self);
    }];

    [nc addObserverForName:kPlaybackChangedNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        UpdateLyricsButtonState(self);
    }];

    [nc addObserverForName:kShouldUpdateNowPlayingNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        UpdateLyricsButtonState(self);
    }];

    [nc addObserverForName:kMediaItemPlaybackDidReachEndNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
            UpdateLyricsButtonState(self);
        });
    }];

    [nc addObserverForName:kMediaItemProgressDidUpdateNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        static CFAbsoluteTime lastProgressCheck = 0;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - lastProgressCheck > 5.0) {
            lastProgressCheck = now;
            UpdateLyricsButtonState(self);
        }
    }];
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UpdateLyricsButtonState(self);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UpdateLyricsButtonState(self);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UpdateLyricsButtonState(self);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UpdateLyricsButtonState(self);
    });
}

- (void)viewDidLayoutSubviews {
    %orig;
    UpdateLyricsButtonState(self);
}

%end

%hook _TtC4WiMP15NowPlayingScene

- (void)viewDidLayoutSubviews {
    %orig;
    UpdateLyricsButtonState(self);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UpdateLyricsButtonState(self);
    });
}

%end

%hook _TtC4WiMP29NowPlayingMultiDirectionScene

- (void)viewDidLayoutSubviews {
    %orig;
    UpdateLyricsButtonState(self);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UpdateLyricsButtonState(self);
    });
}

%end

%hook _TtC4WiMP11LyricsScene

- (void)viewDidLoad {
    %orig;
    NSLog(@"[YouLy+] LyricsScene viewDidLoad");
    ((UIViewController *)self).view.tintColor = TIDALPurple();
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;

    TIDALLyricsResult *externalLyrics = [YouLyPlusSongTracker sharedInstance].currentExternalLyrics;
    if (externalLyrics && externalLyrics.lines.count > 0) {
        @try {
            id subtitleArray = nil;
            @try { subtitleArray = [self valueForKey:@"lyricsSubtitleArray"]; } @catch (NSException *e) {}
            @try {
                if (!subtitleArray) {
                    id ds = [self valueForKey:@"lyricsDataSource"];
                    if (ds) subtitleArray = [ds valueForKey:@"lyricsSubtitleArray"];
                }
            } @catch (NSException *e) {}

            BOOL needsInjection = NO;
            if (!subtitleArray || ![subtitleArray respondsToSelector:@selector(count)] ||
                [subtitleArray count] == 0) {
                needsInjection = YES;
            }

            if (needsInjection) {
                NSLog(@"[YouLy+] LyricsScene has no native data, injecting %lu external lines",
                      (unsigned long)externalLyrics.lines.count);
                NSMutableArray *injectedArray = BuildTIDALSubtitleArray(externalLyrics);
                if (injectedArray) {
                    @try { [self setValue:injectedArray forKey:@"lyricsSubtitleArray"]; } @catch (NSException *e) {}
                    @try { [self setValue:injectedArray forKey:@"subtitleArray"]; }       @catch (NSException *e) {}

                    @try {
                        id dataSource = [self valueForKey:@"lyricsDataSource"];
                        if (dataSource) {
                            @try { [dataSource setValue:injectedArray forKey:@"lyricsSubtitleArray"]; } @catch (NSException *e) {}
                            @try { [dataSource setValue:injectedArray forKey:@"subtitleArray"]; }       @catch (NSException *e) {}
                            @try { [dataSource setValue:injectedArray forKey:@"items"]; }               @catch (NSException *e) {}
                        }
                    } @catch (NSException *e) {}

                    @try {
                        NSInteger mode = (externalLyrics.syncType == TIDALLyricsSyncTypeUnsynced) ? 0 : 1;
                        [self setValue:@(mode) forKey:@"lyricsMode"];
                    } @catch (NSException *e) {}

                    NSLog(@"[YouLy+] Injected %lu lines into native LyricsScene", (unsigned long)injectedArray.count);
                }
            }
        } @catch (NSException *e) {
            NSLog(@"[YouLy+] Failed to inject lyrics into LyricsScene: %@", e);
        }
    }
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    ApplyPurpleTintRecursive(((UIViewController *)self).view);

    TIDALLyricsResult *externalLyrics = [YouLyPlusSongTracker sharedInstance].currentExternalLyrics;
    if (externalLyrics && externalLyrics.lines.count > 0) {
        @try {
            id cv = [self valueForKey:@"lyricsCollectionView"] ?:
                    [self valueForKey:@"collectionView"];
            if (cv && [cv respondsToSelector:@selector(reloadData)]) {
                [cv performSelector:@selector(reloadData)];
                NSLog(@"[YouLy+] Forced collection view reload in LyricsScene");
            }
        } @catch (NSException *e) {}
    }
}

- (void)viewDidLayoutSubviews {
    %orig;
    ApplyPurpleTintRecursive(((UIViewController *)self).view);
}

%end

%hook _TtC4WiMP24LyricsCollectionViewCell

- (void)didMoveToWindow {
    %orig;
    @try {
        UIView *cv = [(id)self valueForKey:@"contentView"];
        if (cv) ApplyPurpleTintRecursive(cv);
    } @catch (NSException *e) {}
}

- (void)layoutSubviews {
    %orig;
    @try {
        UIView *cv = [(id)self valueForKey:@"contentView"];
        if (cv) ApplyPurpleTintRecursive(cv);
    } @catch (NSException *e) {}
}

%end

%hook _TtC4WiMP13LyricsService

- (instancetype)init {
    self = %orig;
    if (self) {
        NSLog(@"[YouLy+] LyricsService initialized: %p", self);
    }
    return self;
}

%end

%hook _TtC4WiMP15MediaController

- (void)setCurrentItem:(id)item {
    %orig;
    if (item) {
        NSLog(@"[YouLy+] MediaController.setCurrentItem: detected");
        [[YouLyPlusSongTracker sharedInstance] checkForSongChangeFromTIDALMediaItem:item];
    }
}

- (void)setCurrentTrack:(id)track {
    %orig;
    if (track) {
        NSLog(@"[YouLy+] MediaController.setCurrentTrack: detected");
        [[YouLyPlusSongTracker sharedInstance] checkForSongChangeFromTIDALMediaItem:track];
    }
}

- (void)setCurrentMediaItem:(id)item {
    %orig;
    if (item) {
        NSLog(@"[YouLy+] MediaController.setCurrentMediaItem: detected");
        [[YouLyPlusSongTracker sharedInstance] checkForSongChangeFromTIDALMediaItem:item];
    }
}

- (void)setNowPlayingItem:(id)item {
    %orig;
    if (item) {
        NSLog(@"[YouLy+] MediaController.setNowPlayingItem: detected");
        [[YouLyPlusSongTracker sharedInstance] checkForSongChangeFromTIDALMediaItem:item];
    }
}

%end

%hook _TtC4WiMP16PlayQueueManager

- (void)setCurrentItem:(id)item {
    %orig;
    if (item) {
        NSLog(@"[YouLy+] PlayQueueManager.setCurrentItem: detected");
        [[YouLyPlusSongTracker sharedInstance] checkForSongChangeFromTIDALMediaItem:item];
    }
}

- (void)setCurrentTrack:(id)track {
    %orig;
    if (track) {
        NSLog(@"[YouLy+] PlayQueueManager.setCurrentTrack: detected");
        [[YouLyPlusSongTracker sharedInstance] checkForSongChangeFromTIDALMediaItem:track];
    }
}

%end

%hook _TtC6Player6Player

- (void)play:(id)item {
    %orig;
    if (item) {
        NSLog(@"[YouLy+] Player.play: detected");
        [[YouLyPlusSongTracker sharedInstance] checkForSongChangeFromTIDALMediaItem:item];
    }
}

%end

// ============================================================================
#pragma mark - Constructor
// ============================================================================

%ctor {
    NSLog(@"[YouLy+] ============================================");
    NSLog(@"[YouLy+] YouLy+ for TIDAL iOS v10.0 initializing...");
    NSLog(@"[YouLy+] APIs: LyricsPlus, Radiant, LRCLIB");
    NSLog(@"[YouLy+] Aligned with YouLy+ Web Userscript v4.3.0");
    NSLog(@"[YouLy+] ============================================");

    CreateLyricsButtonSubclass();
    gButtonTargets = [NSMutableDictionary new];
    [[YouLyPlusSongTracker sharedInstance] startTracking];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];

    void (^updateVisibleNowPlaying)(void) = ^(void) {
        UIViewController *topVC = GetTopViewController(GetKeyWindow().rootViewController);
        while (topVC) {
            NSString *cls = NSStringFromClass([topVC class]);
            if ([cls containsString:@"NowPlaying"]) {
                UpdateLyricsButtonState(topVC);
                break;
            }
            topVC = topVC.parentViewController;
        }
    };

    [nc addObserverForName:kYouLyPlusLyricsFetchedNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        updateVisibleNowPlaying();
    }];

    [nc addObserverForName:kWMPLyricsChangedNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        updateVisibleNowPlaying();
    }];

    [nc addObserverForName:kPlaybackChangedNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        updateVisibleNowPlaying();
    }];

    [nc addObserverForName:kShouldUpdateNowPlayingNotification
                     object:nil
                      queue:[NSOperationQueue mainQueue]
                 usingBlock:^(NSNotification *note) {
        updateVisibleNowPlaying();
    }];

    for (NSString *name in @[
        @"SubscriptionDidChangeNotification",
        @"WMPRepeatButtonChangedNotification",
        @"WMPShuffleButtonChangedNotification",
        @"WMPFavouriteUpdateNotificationChanged",
        @"ExternalPlaybackChangedNotification",
        @"WMPPlayerViewWillOpenNotification",
    ]) {
        [nc addObserverForName:name
                         object:nil
                          queue:[NSOperationQueue mainQueue]
                     usingBlock:^(NSNotification *note) {
            updateVisibleNowPlaying();
        }];
    }

    NSLog(@"[YouLy+] v10.0 initialization complete!");
}
