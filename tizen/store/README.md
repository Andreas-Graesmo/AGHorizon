# AG Horizon in Samsung's TV Seller Office

What a beta (and later a release) on Samsung TVs needs, gathered in one place. Seller Office's own forms have the last
word on sizes and fields: where they ask for something not here, it is quick to make.

## The package

1. Take the build from GitHub Actions: **Samsung TV** › the run for the commit › Artifacts › `AG-Horizon-Tizen`
   (built with the TMDB key from the repository secret), or build it yourself: `cd tizen && npm ci && npm run build`.
2. Open `build/www` in VS Code with the Tizen extension, choose your **Samsung certificate profile** and **Build
   Project**. The `.wgt` it makes is what you upload. Use the same certificate profile every time: an app signed with
   another one can't update the one on the TV.
3. The version Seller Office sees is three numbers made from `package.json` (`build.js`): `3.4.0-beta.10` → `3.4.10`,
   `3.4.0` → `3.4.99`, `3.4.1-beta.2` → `3.4.102`. Each upload needs a higher one than the last: raise the beta number
   in `package.json` for every new upload.

Package facts for the form: application ID `AGHorizon1.AGHorizon`, package `AGHorizon1`, required Tizen version 5.0,
privileges `internet`, `tv.inputdevice`, `productinfo` (Samsung). Tested on a 2021 TV (Tizen 6.0); 2019–2020 models
(Tizen 5.0–5.5) have older browsers and haven't been tried, so a first beta is safest offered to 2021 and newer models.

## Pictures

- Icon: `../icon.png` (512 × 512, square, no transparency). If the form asks for other sizes, they are made from it.
- Screenshots, 1920 × 1080, with the fictional demo catalogue (no real channels or films):
  `1-dashboard.png`, `2-live-tv.png`, `3-tv-guide.png`, `4-movies.png`, `5-series.png`.

## Texts

**Name:** AG Horizon

**Short description (EN):** Watch your own IPTV playlists – live TV, guide, movies and series.

**Short description (NO):** Se dine egne IPTV-spillelister – direkte-TV, TV-guide, filmer og serier.

**Description (EN):**

> AG Horizon plays the IPTV service you already have. Add your Xtream Codes login or an M3U playlist link, and get
> live TV with a full TV guide, catch-up where your provider offers it, and your movies and series with posters,
> plots and cast.
>
> • Live TV with the programme on now and next, and a guide that scrolls through the day
> • Movies and series with details, seasons and episodes, and where you stopped
> • Dashboard with what's trending, favourites, continue watching and new episodes
> • Football: your teams' matches and the channels showing them
> • Profiles for each person, subtitles and sound tracks, reminders
> • Optional encrypted sync of history and favourites between your devices
>
> AG Horizon contains no channels, films or other content. You need a subscription with an IPTV provider, and you are
> responsible for having the right to watch what you add.

**Description (NO):**

> AG Horizon spiller av IPTV-tjenesten du allerede har. Legg inn Xtream Codes-innloggingen din eller en lenke til en
> M3U-spilleliste, og få direkte-TV med full TV-guide, catch-up der leverandøren har det, og filmene og seriene dine
> med plakater, handling og skuespillere.
>
> • Direkte-TV med hva som går nå og etterpå, og en guide som blar gjennom dagen
> • Filmer og serier med detaljer, sesonger og episoder, og hvor du stoppet
> • Dashbord med det som trender, favoritter, fortsett å se og nye episoder
> • Fotball: lagene dine sine kamper og kanalene som viser dem
> • Profiler for hver person, undertekster og lydspor, påminnelser
> • Valgfri kryptert synkronisering av historikk og favoritter mellom enhetene dine
>
> AG Horizon inneholder ingen kanaler, filmer eller annet innhold. Du trenger et abonnement hos en IPTV-leverandør, og
> du er selv ansvarlig for å ha rett til å se det du legger inn.

**Category:** Video (or Entertainment, where Video isn't offered)

**Keywords:** IPTV, M3U, Xtream, live TV, TV guide, EPG, player

**Age rating:** the app itself shows no content; what plays is the user's own provider's. Answer the questionnaire for
the app (no violence, no purchases, no ads, no user-to-user chat).

**Price:** free. **In-app purchases / ads:** none.

**Privacy policy:** https://andreas-graesmo.github.io/AGHorizon/privacy.html

**Support:** https://github.com/Andreas-Graesmo/AGHorizon/issues, and the e-mail address on the privacy page.

## For Samsung's testers (review notes)

> AG Horizon is a player for the user's own IPTV subscription and ships with no content. To try it, add a free, legal
> playlist: open the app › Add playlist › M3U URL, and enter
> `https://iptv-org.github.io/iptv/countries/no.m3u` (public free-to-air channels collected by the iptv-org project).
> The guide, Trending and Top rated work without any further set-up. Keys: arrows and OK to move and choose, Back to
> go back (and to leave the player), CH +/− to change channel while watching, the number keys to pick a channel.

## Checklist

- [ ] Seller Office account (sign in with the Samsung account the certificate was made with) and the seller /
      partnership request accepted
- [ ] App registered: name, application ID from the package, countries, model years (2021 and newer to begin with)
- [ ] `.wgt` built and signed with the Samsung certificate profile, version higher than the last upload
- [ ] Icon and screenshots uploaded, texts in English (and Norwegian)
- [ ] Privacy policy and support links
- [ ] Review notes with the test playlist
- [ ] Beta test: testers added (their Samsung accounts or TVs, as the form asks), package submitted for the beta
