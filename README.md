# KSP2 Redux SDK
Unity package for developing mods for KSP2 Redux.

## Installation
Install by adding a package into Unity from Git (https://github.com/KSP2Redux/SDK.git)

## Source player import

Select the installed Redux source player in ThunderKit and run the SDK's
`ImportSourcePlayerToEditor` pipeline. If the selected installation or its
catalog changes while the previous catalog is loaded, restart Unity and
run the import again.

## Linked Addressables

Open `Modding > Linked Addressables > Open Browser...` to create a
`.bkaddressable` asset from the Addressables catalog imported by ThunderKit.
The imported asset has a persistent Unity editor identity, while player content
keeps references to the original external CAB and path ID instead of copying the
source payload into the mod bundle.

The shared editor pipeline uses an editor-only build of AssetTools.NET 3.0.5 and
Unity's Scriptable Build Pipeline. The AssetTools.NET license is included under
`ThirdParty`; the Scriptable Build Pipeline dependency is declared by this
package.

## Prefab patches

Visual prefab-patch authoring uses the `PatchManager.PrefabPatching` assembly
imported from KSP2 Redux by ThunderKit, just like the other game assemblies. The
editor creates variants from linked prefabs and compiles them to Patch Manager's
public declarative manifest format; Patch Manager is not a separate Unity package.

## Checking an existing moon

1. Open one Scaled and one Local prefab together. Stop preview before reviewing
   prefab overrides. Apply the edits you want to keep on each prefab. A copy
   needs its own body ID, orbit, terrain data and local and scaled materials.
   Keep those materials in the body's folder. Shared layer templates can
   stay in a common library.
2. Set **Parent Body** to the exact ID in the selected galaxy, including case.
   A parent from another mod needs that mod and its features enabled. Run
   **Save Body JSON** to register the definition in the mod, then rebuild it
   to regenerate the orbit patch. In the Redux source project, edit the
   galaxy definition directly. Stock body definitions also need direct edits
   because they include data absent from the Scaled prefab. If the mod has
   registered a body under a different file name, **Save Body JSON** shows
   that path and leaves both files alone.
3. For missing layers, check the saved PQSData asset and its companion
   `Data/<asset name>_PQSDataAuthoring.asset`. Recover a missing companion
   from the original project or restore the sources for every packed layer.
   Packed arrays alone cannot recover the original material assignments.
4. Under **Small biome detail**, give each occupied cell an albedo and normal
   map. Supply metallic maps for every occupied cell or omit them throughout.
   Use **Enable layer** in the validation report for a muted layer you want
   visible. Check subzone weights and any enabled height or slope filters.
5. If the two height scales differ, the renderer uses the value on PQSData.
   Choose the copy direction that preserves the intended scale. Run
   **Recalculate min/max from heightmap** after changing heights. The result
   is a sampled estimate relative to sea level and excludes decals. On uneven
   terrain the upper bound includes at least 10 m of clearance above the peak.
   Allow extra clearance for taller decals.
6. Use **Force Repack** after restoring sources, then **Bake Body Surface**
   to update the distant view. Check the surface up close and from orbit.
   Save the updated body JSON and rebuild the mod after making changes.

## Snapshot releases

SDK snapshots use a game-versioned SemVer tag and are published to the public Unity registry. See [.github/RELEASING.md](.github/RELEASING.md) for the release process.
