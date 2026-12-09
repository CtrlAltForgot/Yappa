# Bundled fonts

These fonts ship inside the Yappa client so members can pick an interface
font, and a font for their own name and messages that looks the same for
everyone. All are licensed under the SIL Open Font License 1.1 (texts in
`licenses/`, also shown in the app's license page).

Source: the `ofl/` directory of https://github.com/google/fonts (December
2026). Variable fonts were instanced to static Regular (400) and Bold (700)
files and subset to Latin, Latin Extended, Greek, Cyrillic and common
punctuation and symbols with fontTools. Characters outside those ranges fall
back to the system font. Inter uses optical size 14.

Ids and families are listed in `client/lib/app/yappa_fonts.dart`; the server
accepts the same ids (`server/src/profile-fonts.js`). Renaming or removing a
font changes what members' saved choices mean, so prefer adding.
