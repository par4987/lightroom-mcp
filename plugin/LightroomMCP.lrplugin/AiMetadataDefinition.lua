-- Declares the plug-in's private per-photo metadata fields. Lightroom
-- refuses setPropertyForPlugin/getPropertyForPlugin for a field that is not
-- declared here ("Attempt to access property ... that's not declared in
-- Info.lua"), and Info.lua points at this file with LrMetadataProvider.
--
-- These are catalog bookkeeping only: they never reach IPTC, XMP, keywords or
-- export metadata.
return {
    schemaVersion = 1,
    metadataFieldsForPhotos = {
        { id = 'aiScore', dataType = 'string', version = 1 },
        { id = 'aiReason', dataType = 'string', version = 1 },
    },
}
