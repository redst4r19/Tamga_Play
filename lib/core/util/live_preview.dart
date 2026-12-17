bool shouldEnterLivePreviewFullscreen({
  required int? previewItemId,
  required int activatedItemId,
  required bool previewReadyOrLoading,
}) =>
    previewItemId == activatedItemId && previewReadyOrLoading;
