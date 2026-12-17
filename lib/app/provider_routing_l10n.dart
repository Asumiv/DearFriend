part of 'app_l10n.dart';

extension ProviderRoutingL10n on AppL10n {
  String get apiRoutesTitle => _pick('模型能力与备用接口', '模型能力與備援介面', 'Model capabilities and routing');
  String get apiRoutesIntro => _pick(
    '备用接口和独立图片识别默认关闭。下列选项、授权和统计仅保存在本机，不随聊天备份或同步。',
    '備援介面與獨立圖片辨識預設關閉。下列選項、授權與統計僅儲存在本機，不隨聊天備份或同步。',
    'Fallback and separate image recognition are off by default. Settings, approvals and usage below stay on this device, out of backups and sync.',
  );
  String get apiRouteSource => _pick('主要接口', '主要介面', 'Primary endpoint');
  String get apiRouteDestination => _pick('接收接口', '接收介面', 'Receiving endpoint');
  String get apiRouteChooseDestination => _pick('选择接收接口', '選擇接收介面', 'Choose an endpoint');
  String get apiRouteAddProvider => _pick('请先添加另一个已配置的接口。', '請先新增另一個已設定的介面。', 'Add another configured endpoint first.');
  String get apiRouteFallback => _pick('故障转移', '故障轉移', 'Automatic fallback');
  String get apiRouteVision => _pick('独立图片识别', '獨立圖片辨識', 'Separate image recognition');
  String get apiRouteOff => _pick('已关闭', '已關閉', 'Off');
  String get apiRouteApproved => _pick('已授权', '已授權', 'Approved');
  String get apiRouteVisionUnavailable => _pick(
    '目标模型目前标记为不支持视觉。',
    '目標模型目前標記為不支援視覺。',
    'The selected model is currently marked as text-only.',
  );
  String get apiRouteConfigure => _pick('配置', '設定', 'Configure');
  String get apiRouteRevoke => _pick('撤销授权', '撤銷授權', 'Revoke');
  String get apiRouteConfirm => _pick('确认并授权', '確認並授權', 'Approve transfer');
  String get apiRouteFallbackWarning => _pick(
    '仅应用内聊天。主接口在开始回复前出现符合条件的故障时，备用接口可尝试一次，并接收该次请求中的聊天内容、记忆和摘要。这个接口的服务商可能与主接口不同。',
    '僅限應用程式內聊天。主要介面在開始回覆前發生符合條件的故障時，備援介面可嘗試一次，並接收該次請求中的聊天內容、記憶與摘要。其服務商可能與主要介面不同。',
    'In-app chats only. If an eligible failure occurs before the primary endpoint starts replying, the fallback can try once. It may receive chat text, memories and summaries. Its provider may differ from the primary one.',
  );
  String get apiRouteApproveImages => _pick(
    '同时允许向此备用接口传送请求中的原始图片',
    '同時允許向此備援介面傳送請求中的原始圖片',
    'Also allow original images in the request to be sent to this fallback',
  );
  String get apiRouteImagesAllowed => _pick('允许传送原始图片', '允許傳送原始圖片', 'Original images allowed');
  String get apiRouteImagesNotAllowed => _pick('不允许传送原始图片', '不允許傳送原始圖片', 'Original images not allowed');
  String get apiRouteVisionWarning => _pick(
    '符合条件的当前聊天图片将发送到下方接口，不附带聊天文字、历史、记忆或摘要。识别结果会作为参考交给主聊天接口。请仅在信任接收方时授权。',
    '符合條件的目前聊天圖片將傳送至下方介面，不附帶聊天文字、歷史、記憶或摘要。辨識結果會作為參考交給主要聊天介面。請僅在信任接收方時授權。',
    'Eligible images from the current chat turn go to the endpoint below without chat text, history, memories or summaries. The recognition result goes to the primary chat model as reference. Approve only if you trust the recipient.',
  );
  String get apiRouteSaved => _pick('已保存设置', '已儲存設定', 'Settings saved');
  String get apiRouteSaveError => _pick(
    '未能保存设置。请检查接口和模型是否可用。',
    '無法儲存設定。請檢查介面與模型是否可用。',
    'Could not save. Check that the endpoints and models are available.',
  );
  String get apiRouteChanged => _pick(
    '接口或模型已更改，请重新检查后再授权或保存。',
    '介面或模型已變更，請重新檢查後再授權或儲存。',
    'The endpoint or model changed. Review it again before approving or saving.',
  );
  String get apiCapTitle => _pick('当前模型能力', '目前模型能力', 'Current model capabilities');
  String get apiCapVision => _pick('视觉', '視覺', 'Vision');
  String get apiCapReasoning => _pick('推理', '推理', 'Reasoning');
  String get apiCapContext => _pick('上下文窗口', '上下文視窗', 'Context window');
  String get apiCapMetadata => _pick('接口报告', '介面回報', 'Provider metadata');
  String get apiCapInferred => _pick('推断', '推斷', 'Inferred');
  String get apiCapManual => _pick('手动覆盖', '手動覆寫', 'Manual override');
  String get apiCapUnknown => _pick('未知', '未知', 'Unknown');
  String get apiCapYes => _pick('支持', '支援', 'Supported');
  String get apiCapNo => _pick('不支持', '不支援', 'Not supported');
  String get apiCapAuto => _pick('自动', '自動', 'Automatic');
  String get apiCapDiscover => _pick('检测模型能力', '偵測模型能力', 'Discover model capabilities');
  String apiCapDiscovered(int count) => _pick('已读取 $count 个模型的信息', '已讀取 $count 個模型的資訊', 'Read metadata for $count models');
  String get apiCapDiscoveryError => _pick(
    '无法读取模型信息。检查接口权限或手动覆盖。',
    '無法讀取模型資訊。請檢查介面權限或手動覆寫。',
    'Could not read model metadata. Check endpoint permissions or use manual overrides.',
  );
  String get apiCapContextHelp => _pick(
    '留空使用自动识别。可填 1 至 2,000,000 Token。',
    '留白使用自動辨識。可填 1 至 2,000,000 Token。',
    'Leave blank for automatic detection. Enter 1 to 2,000,000 tokens.',
  );
  String get apiCapContextInvalid => _pick('请输入范围内的整数。', '請輸入範圍內的整數。', 'Enter a whole number in range.');
  String get apiUsageTitle => _pick('本机 API 用量与费用', '本機 API 用量與費用', 'Local API usage and costs');
  String get apiUsageReportedLabel => _pick('服务商上报', '服務商回報', 'Provider-reported');
  String get apiUsageEstimatedLabel => _pick('本地估算', '本機估算', 'Locally estimated');
  String get apiUsageInputAmount => _pick('输入 Token', '輸入 Token', 'Input tokens');
  String get apiUsageOutputAmount => _pick('输出 Token', '輸出 Token', 'Output tokens');
  String get apiUsageCostTitle => _pick('费用估算', '費用估算', 'Estimated costs');
  String apiUsageAttempts(int model, int success, int lists, int tests) => _pick(
    '模型请求 $model 次（成功 $success 次）；模型列表请求 $lists 次，连接测试 $tests 次。',
    '模型請求 $model 次（成功 $success 次）；模型清單請求 $lists 次，連線測試 $tests 次。',
    'Model attempts: $model ($success successful). Model-list attempts: $lists. Connection checks: $tests.',
  );
  String get apiUsageNoCost => _pick(
    '暂无可计价记录。配置对应模型的费率后统计，不是实际账单。',
    '暫無可計價記錄。設定對應模型的費率後統計，不是實際帳單。',
    'No priced usage yet. Set rates for the model to estimate future costs; these are not actual charges.',
  );
  String apiUsageCost(String reported, String estimated) => _pick(
    '按报告用量 $reported；按部分或全部估算用量 $estimated',
    '按回報用量 $reported；按部分或全部估算用量 $estimated',
    '$reported from reported usage; $estimated using partly or fully estimated usage',
  );
  String get apiUsageCostNote => _pick(
    '仅显示已配置费率的请求的估算费用；无币种换算，不是实际账单。',
    '僅顯示已設定費率的請求的估算費用；不換算幣別，不是實際帳單。',
    'Costs are estimates for requests with configured rates. Currencies are not converted; this is not a bill.',
  );
  String get apiUsageRates => _pick('此模型的费率', '此模型的費率', 'Rates for this model');
  String get apiUsageClearRates => _pick('清除费率', '清除費率', 'Clear rates');
  String get apiUsageCurrency => _pick('三位币种代码（如 CNY）', '三位幣別代碼（如 TWD）', 'Three-letter currency code (e.g. USD)');
  String get apiUsageInputRate => _pick('每百万输入 Token 的费率', '每百萬輸入 Token 的費率', 'Rate per million input tokens');
  String get apiUsageOutputRate => _pick('每百万输出 Token 的费率', '每百萬輸出 Token 的費率', 'Rate per million output tokens');
  String get apiUsageRateInvalid => _pick('请输入 0 至 100,000 的数字。', '請輸入 0 至 100,000 的數字。', 'Enter a number from 0 to 100,000.');
  String get apiUsageCurrencyInvalid => _pick('请输入三个英文字母。', '請輸入三個英文字母。', 'Enter three letters.');
}
