# TiviMate reference notes

I examined the supplied Android package offline without launching it. The desktop design uses original code and artwork.

## What the package shows

- REA identified an APK with three DEX files and native libraries, including the FFmpeg JNI library. Packaging alone does not establish which player handles a given stream.
- The manifest decoded with standalone JADX identifies TiviMate 5.3.3 (ar.tvplayer.tv). It declares PlaylistWizardActivity, PlaylistNameActivity and DeletePlaylistActivity separately from TvGuideUrlActivity, TvGuideSourceNameActivity and DeleteTvGuideSourceActivity. This suggests independent playlist and guide management.
- Default Android string resources describe M3U input, separate playlist and EPG updates, hourly intervals and refresh on startup (0x7f13032c and 0x7f1303e4 through 0x7f1303f0). A recovered call in defpackage/C4055.java at line 664 refers to UpdateTvGuideWorker. The worker implementation was unavailable.
- Guide resources mention group and preview modes, a full-height current-time marker, channel numbers, two-line titles, descriptions and logo sources (0x7f130262–265, 0x7f130325–329, 0x7f1303a3, 0x7f1303a7, 0x7f1303b0 and 0x7f1303de). A season label appears at 0x7f130484. These clues informed the design. They do not confirm exact layout, episode grouping logic or default settings.

## Evidence and limits

REA archive inspection `ev_2868e4f392680f08be2b003a9c348a0e50554cc9026423de9d898319f67cc98a`  
REA inventory `ev_27c34845f5ffae636c43e85d7d2a2ce97de3b526914aeb5c233b9ec6709e4ffe`  
APK SHA-256 `beaebb25bf818450bf496d4cefb16885b190f156815dea280c31eaae0909ee6c`

REA lacked its JADX bridge JAR and apktool launcher. The manifest, resources and call site above come from a separate local JADX pass, which reported 55 errors. No runtime tests of the Android application were performed. The seven-day range, duration scaling, season dropdown and 2–24-hour choices are desktop requirements.
