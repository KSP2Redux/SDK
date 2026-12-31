# KSP2 Redux SDK
Unity package for developing mods for KSP2 Redux.

## Installation
Install by adding a package into Unity from Git (https://github.com/KSP2Redux/SDK.git)

## Source player import

Select the installed Redux source player in ThunderKit and run the SDK's
`ImportSourcePlayerToEditor` pipeline. If the selected installation or its
catalog changes while the previous catalog is loaded, restart Unity and
run the import again.

**Test In Player** uses the installation selected in ThunderKit. If a mod
created with an older SDK still points at another installation, select the
mod asset and choose **Refresh Thunderkit Pipelines**. This regenerates the
build pipelines, so save any manual pipeline edits first.

## Linked Addressables

Open `Modding > Linked Addressables > Open Browser...` to create a
`.bkaddressable` asset from the Addressables catalog imported by ThunderKit.
The imported asset has a persistent Unity editor identity. Translated content
uses the original external CAB and path ID. A normal Addressables mod build can
bundle its own copy, so a linked object can have a different identity in flight.

If an older link reports a missing bundle after a game update, open the
browser and create the same link again in its original folder. The SDK
reuses the file and its Unity identity when it can identify a single
matching link. Multiple candidates are left alone.

The shared editor pipeline uses an editor-only build of AssetTools.NET 3.0.5 and
Unity's Scriptable Build Pipeline. The AssetTools.NET license is included under
`ThirdParty`; the Scriptable Build Pipeline dependency is declared by this
package.

## Stars and flares

1. Select a folder in the mod and open **Assets > Redux SDK > Planet Authoring >
   Celestial Body**. Choose **Star** and give it a unique body key. The wizard
   uses Kerbol as a starting point for the mesh, material, lighting and flare.
   It links the atlas for you. Leave **Flare Batches** empty.
2. On the scaled prefab, open **General > Galaxy > Set Up Star Position**.
   Leave **Parent Body** empty for a root star. Enter its position from the
   galactic origin in light-years. In the default galaxy, Kerbol occupies
   (0, 0, 0) and (3, 0, 0) puts the new star three light-years away.
   Players with fixed one-light-year spheres of influence need at least two
   light-years between such stars. Manilius sizes root spheres dynamically.
3. Choose **Save Body JSON** after changing body properties. The mod build
   writes the galaxy patch from the position settings. Set a planet's parent
   to the star's body key under **General > Orbit**.
4. Build and install the mod. Enable it in the campaign's feature selection
   before loading the save. The game can load the mod's catalog while leaving
   its galaxy patch disabled for that campaign.

For an existing star, put **Celestial Body Lighting** and **Celestial Body Lens
Flare** on the scaled root. Assign the star's own **ProFlare** child to the
latter. Use a linked `MegaAtlas.prefab`, configure the flare elements, turn off
**Use Max Distance** and leave **Flare Batches** empty. The game supplies the
batch and creates the directional lights. If your mod bundles a copy of the
atlas, the game also needs support for registering linked atlas copies.
Check the validation report for missing components and falloff settings.

Root stars use the double-precision `GalacticPosition` field from Manilius.
The player must support this field. A star with a parent uses the same orbit
patch as a planet. Binary systems need a player that supports their hierarchy.
Galaxies without the field still use the matching `friendlyName` entry in
`InterstellarNeighborhood.json`. If two suns appear together after a teleport,
check their positions and the exact spelling of the body keys first.

## Prefab patches

Visual prefab-patch authoring uses the `PatchManager.PrefabPatching` assembly
imported from KSP2 Redux by ThunderKit, just like the other game assemblies. The
editor creates variants from linked prefabs and compiles them to Patch Manager's
public declarative manifest format; Patch Manager is not a separate Unity package.

## Snapshot releases

SDK snapshots use a game-versioned SemVer tag and are published to the public Unity registry. See [.github/RELEASING.md](.github/RELEASING.md) for the release process.
