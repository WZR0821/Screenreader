"""Generate the two iOS 26 result-only shortcuts. Sign locally with Shortcuts."""
import plistlib
import subprocess
import tempfile
import uuid
from pathlib import Path

root = Path(__file__).resolve().parents[1] / 'ScreenTranslate/Resources'
bundle = 'com.raydon.ScreenTranslate'

def workflow(intent, text):
    source_id = str(uuid.uuid4()).upper()
    output = {'Value': {'OutputName': '剪贴板' if text else '截屏', 'OutputUUID': source_id,
                        'Type': 'ActionOutput'}, 'WFSerializationType': 'WFTextTokenAttachment'}
    if text:
        output = {'Value': {'string': '\ufffc', 'attachmentsByRange': {'{0, 1}': output['Value']}},
                  'WFSerializationType': 'WFTextTokenString'}
    actions = [
        {'WFWorkflowActionIdentifier': 'is.workflow.actions.' + ('getclipboard' if text else 'takescreenshot'),
         'WFWorkflowActionParameters': {'UUID': source_id}},
        {'WFWorkflowActionIdentifier': bundle + '.' + intent, 'WFWorkflowActionParameters': {
            'AppIntentDescriptor': {'AppIntentIdentifier': intent, 'BundleIdentifier': bundle, 'Name': '读屏'},
            'text' if text else 'image': output, 'ShowWhenRun': True, 'UUID': str(uuid.uuid4()).upper()}}
    ]
    return dict(WFWorkflowActions=actions, WFWorkflowClientVersion='2607.1.13',
                WFWorkflowIcon=dict(WFWorkflowIconGlyphNumber=61440, WFWorkflowIconStartColor=463140863),
                WFWorkflowMinimumClientVersion=900, WFWorkflowMinimumClientVersionString='900',
                WFWorkflowTypes=[], WFWorkflowHasOutputFallback=False, WFWorkflowImportQuestions=[],
                WFWorkflowInputContentItemClasses=[], WFWorkflowOutputContentItemClasses=[],
                WFQuickActionSurfaces=[], WFWorkflowHasShortcutInputVariables=False)

if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as tmp:
        for name, intent in [('读屏弹窗', 'ScreenCardIntent'), ('读屏文字', 'TextCardIntent')]:
            source = Path(tmp) / (name + '.shortcut')
            source.write_bytes(plistlib.dumps(workflow(intent, name == '读屏文字'), fmt=plistlib.FMT_BINARY))
            subprocess.run(['shortcuts','sign','--mode','anyone','-i',source,'-o',root / source.name],check=True)
