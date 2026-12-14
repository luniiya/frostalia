import QtQuick
import QtTest
import "../Helpers/ModelUsageOrder.js" as ModelUsageOrder

TestCase {
  name: "ModelUsageOrder"

  function test_orderedIds_data() {
    return [
          {
            tag: "empty keeps default",
            order: [],
            expected: ModelUsageOrder.defaultOrder
          },
          {
            tag: "missing setting keeps default",
            order: undefined,
            expected: ModelUsageOrder.defaultOrder
          },
          {
            tag: "full custom order",
            order: ["zen", "antigravity", "claude", "codex", "openrouter", "copilot"],
            expected: ["zen", "antigravity", "claude", "codex", "openrouter", "copilot"]
          },
          {
            tag: "partial order appends the rest",
            order: ["antigravity"],
            expected: ["antigravity", "claude", "codex", "copilot", "openrouter", "zen"]
          },
          {
            tag: "unknown ids are ignored",
            order: ["nope", "codex"],
            expected: ["codex", "claude", "copilot", "antigravity", "openrouter", "zen"]
          }
        ];
  }

  function test_orderedIds(data) {
    compare(ModelUsageOrder.orderedIds(data.order), data.expected);
  }

  function test_sortByOrderSortsObjects() {
    const items = [
            {
              providerId: "claude"
            },
            {
              providerId: "codex"
            },
            {
              providerId: "antigravity"
            }
          ];
    const sorted = ModelUsageOrder.sortByOrder(items, ["antigravity", "claude"], item => item.providerId);
    compare(sorted.map(item => item.providerId), ["antigravity", "claude", "codex"]);
    compare(items[0].providerId, "claude");
  }

  function test_renamed() {
    compare(ModelUsageOrder.renamed(["zen", "gemini", "claude"], "gemini", "antigravity"), ["zen", "antigravity", "claude"]);
    // Both ids saved: the renamed one keeps the first place
    compare(ModelUsageOrder.renamed(["gemini", "claude", "antigravity"], "gemini", "antigravity"), ["antigravity", "claude"]);
    compare(ModelUsageOrder.renamed(undefined, "gemini", "antigravity"), null);
  }

  function test_moved() {
    compare(ModelUsageOrder.moved([], 3, 0), ["antigravity", "claude", "codex", "copilot", "openrouter", "zen"]);
    compare(ModelUsageOrder.moved(["zen"], 0, 5), ["claude", "codex", "copilot", "antigravity", "openrouter", "zen"]);
  }

  function test_movedOutOfRangeIsNoop() {
    compare(ModelUsageOrder.moved([], -1, 2), ModelUsageOrder.defaultOrder);
    compare(ModelUsageOrder.moved([], 0, 6), ModelUsageOrder.defaultOrder);
  }
}
