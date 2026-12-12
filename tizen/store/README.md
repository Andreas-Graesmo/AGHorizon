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
privileges `internet`, `tv.inputdevice` and `productinfo` (the TV's model, to name it in Sync). Tested on a 2021 TV (Tizen 6.0); 2019–2020 models
(Tizen 5.0–5.5) have older browsers and haven't been tried, so a first beta is safest offered to 2021 and newer models.

## Pictures

What goes in which field of Seller Office's form (all within its size limits; `make-pictures.js` draws them again):

| Field | File | Size |
|---|---|---|
| Icon images › 1920×1080 › Logo asset with transparency | `icon-logo-1920x1080.png` | 1920 × 1080, PNG with transparency, 24 KB |
| Icon images › 1920×1080 › Background image | `icon-background-1920x1080.jpg` | 1920 × 1080, JPG, 26 KB |
| Icon images › 512×423 full colour asset | `icon-512x423.png` | 512 × 423, PNG, 71 KB |
| Background image (the app's page in the TV's store) | `detail-background-1920x1080.jpg` | 1920 × 1080, JPG, 113 KB; the left 40 % is dark for Samsung's text |
| Screenshot images 1–5 | `1-dashboard.jpg`, `2-live-tv.jpg`, `3-tv-guide.jpg`, `4-movies.jpg`, `5-series.jpg` | 1920 × 1080, JPG, 120–270 KB |

The screenshots show the fictional demo catalogue (no real channels or films). Screenshot 3 may not show on every TV
model (Seller Office says so), so the guide is there and not one of the first two. The app's own icon in the package is
`../icon.png` (512 × 512).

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

**Privacy policy:** https://andreas-graesmo.github.io/AGHorizon/privacy.html (Korean: https://andreas-graesmo.github.io/AGHorizon/privacy-ko.html, live once `test` is merged into `main`)

**Support:** https://github.com/Andreas-Graesmo/AGHorizon/issues, and the e-mail address on the privacy page.

## For Samsung's testers (review notes)

> AG Horizon is a player for the user's own IPTV subscription and ships with no content. To try it, add a free, legal
> playlist: open the app › Add playlist › M3U URL, and enter
> `https://iptv-org.github.io/iptv/countries/us.m3u` (public free-to-air channels collected by the iptv-org project).
> The guide, Trending and Top rated work without any further set-up. Keys: arrows and OK to move and choose, Back to
> go back (and to leave the player), CH +/− to change channel while watching, the number keys to pick a channel.

## App Description File

`AG Horizon App Description.pptx`: Samsung's template (v1.42) filled in – UI structure, usage scenario, menus with
screenshots, key policy, languages. Upload it under Verification Info › App Description File; update its revision
history when the app changes in a way testers would notice.

## Checklist

- [ ] Seller Office account (sign in with the Samsung account the certificate was made with) and the seller /
      partnership request accepted
- [ ] App registered: name, application ID from the package, countries, model years (2021 and newer to begin with)
- [ ] `.wgt` built and signed with the Samsung certificate profile, version higher than the last upload
- [ ] Icon and screenshots uploaded, texts in English (and Norwegian)
- [ ] Privacy policy and support links
- [ ] Review notes with the test playlist
- [ ] Beta test: testers added (their Samsung accounts or TVs, as the form asks), package submitted for the beta
