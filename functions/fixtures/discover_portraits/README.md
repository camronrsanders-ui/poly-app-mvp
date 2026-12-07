# Local Discover portrait fixtures

These portraits are fictional test assets for the guarded Firebase
emulator seed only. They do not depict Polycircle members, founders, or
other known people, and production code does not reference them.

`functions/scripts/seed_emulator.cjs` uploads the selected fixture count
to the local Storage emulator — into the Admin SDK's **default bucket**
(the bucket every profile-photo callable resolves), never a side bucket —
and creates matching server-owned `profile_media` records. The app still
retrieves every image through the existing protected profile-media
callable. The seed refuses to run unless Auth, Firestore, and Storage
hosts are loopback emulators, and it fails loudly if an uploaded portrait
does not land in the callable's bucket.

## `profile-NN.jpg` — generated stress portraits

These are fictional, AI-generated test assets. Generated with the
built-in Codex image-generation tool on 2026-08-18 as two natural
editorial portrait contact sheets, then cropped to 384×384 JPEGs for
local visual testing. Used for the high-count Discover stress profiles.

## `cast-*.jpg` — the demo cast (real photographs)

Real portrait photographs downloaded from Unsplash (Unsplash License —
free to use, no attribution required) on 2026-12-06, cropped to 384×384
JPEGs. Each is the face of one named demo-cast member in the seed, so the
local rig shows the app the way the founder will judge it: with people
in it. Source image URLs:

- `cast-alex.jpg` — https://images.unsplash.com/photo-1519345182560-3f2917c472ef
- `cast-riley.jpg` — https://images.unsplash.com/photo-1544005313-94ddf0286df2
- `cast-jordan.jpg` — https://images.unsplash.com/photo-1547425260-76bcadfb4f2c
- `cast-01.jpg` — https://images.unsplash.com/photo-1463453091185-61582044d556
- `cast-02.jpg` — https://images.unsplash.com/photo-1531123897727-8f129e1688ce
- `cast-03.jpg` — https://images.unsplash.com/photo-1531384441138-2736e62e0919
- `cast-04.jpg` — https://images.unsplash.com/photo-1589156280159-27698a70f29e
- `cast-05.jpg` — https://images.unsplash.com/photo-1521119989659-a83eee488004
- `cast-06.jpg` — https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d
- `cast-07.jpg` — https://images.unsplash.com/photo-1494790108377-be9c29b29330
- `cast-08.jpg` — https://images.unsplash.com/photo-1595152772835-219674b2a8a6
- `cast-09.jpg` — https://images.unsplash.com/photo-1567532939604-b6b5b0db2604
- `cast-10.jpg` — https://images.unsplash.com/photo-1506794778202-cad84cf45f1d
- `cast-11.jpg` — https://images.unsplash.com/photo-1534528741775-53994a69daeb
- `cast-12.jpg` — https://images.unsplash.com/photo-1542909168-82c3e7fdca5c
- `cast-13.jpg` — https://images.unsplash.com/photo-1519085360753-af0119f7cbe7
