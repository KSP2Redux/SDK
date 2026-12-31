using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Ksp2UnityTools.Editor.API;
using ThunderKit.Core.Attributes;
using ThunderKit.Core.Manifests;
using ThunderKit.Core.Paths;
using ThunderKit.Core.Pipelines;

namespace Ksp2UnityTools.Editor.Modding.Thunderkit
{
    [PipelineSupport(typeof(Pipeline))]
    [ManifestProcessor]
    [RequiresManifestDatumType(typeof(CopyFolderDatum))]
    public class StageFolder : PipelineJob
    {
        // Old generated manifests store absolute paths. Check every stage before either install is cleared.
        internal static void ValidatePlayerPaths(Pipeline pipeline, string testingFolder)
        {
            string root = testingFolder + Path.DirectorySeparatorChar;
            foreach (ManifestDatum datum in pipeline.manifest.Data.OfType<ManifestDatum>())
            {
                if (datum is CopyFolderDatum copy)
                    Check(copy.destinationPath);
                if (datum is AddressablesGroupDatum groups)
                    Check(groups.targetFolder);
                foreach (string path in datum.StagingPaths ?? Array.Empty<string>())
                    Check(path);
            }

            void Check(string path)
            {
                string destination = Path.GetFullPath(path.Resolve(pipeline, pipeline));
                if (!destination.StartsWith(root, StringComparison.OrdinalIgnoreCase) || destination.Length == root.Length)
                    throw new InvalidOperationException($"'{destination}' is outside the selected game's testing folder. Refresh ThunderKit on the mod before building.");
            }
        }

        public override Task Execute(Pipeline pipeline)
        {
            // A modder can also run this pipeline directly from ThunderKit.
            if (pipeline.name == Mod.PLAYER_PIPELINE)
                ValidatePlayerPaths(pipeline, Mod.PlayerTestingFolder);

            IEnumerable<CopyFolderDatum> datums = pipeline.manifest.Data.OfType<CopyFolderDatum>();
            foreach (CopyFolderDatum datum in datums)
            {
                string destination = datum.destinationPath.Resolve(pipeline, this);
                if (Directory.Exists(destination))
                {
                    Directory.Delete(destination, true);
                }

                Directory.CreateDirectory(destination);
                KSP2UnityTools.CopyDirectory(datum.sourcePath, destination, true);
            }

            return Task.CompletedTask;
        }
    }
}
