import QtQuick
import "../../Helpers/ModelUsageOrder.js" as ModelUsageOrder

QtObject {
  // The Gemini CLI AI usage provider became Antigravity: keep it enabled if Gemini was,
  // and in Gemini's place in the provider order.
  function migrate(adapter, logger, rawJson) {
    logger.i("Settings", "Migrating settings to v77 (Gemini usage -> Antigravity)");

    const usage = rawJson?.modelUsage;
    if (!usage)
      return true;
    if (typeof usage.geminiEnabled === "boolean")
      adapter.modelUsage.antigravityEnabled = usage.geminiEnabled;
    const order = ModelUsageOrder.renamed(usage.providerOrder, "gemini", "antigravity");
    if (order)
      adapter.modelUsage.providerOrder = order;
    return true;
  }
}
