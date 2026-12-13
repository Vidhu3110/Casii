# Third-party notices

This repository redistributes machine-learning models made by other people, in `MyApp/Resources/`. These models are **not** covered by any license that applies to the app's own source code. Each one stays under its own license, and nothing in this repository adds terms or restrictions to them.

This file gives the attributions, change notes and license texts those licenses require. The license texts below were copied verbatim from their upstream sources. Where a license applies, the material is provided **as is**, without warranties of any kind, as described in that license.

## Summary

| Component | Where | License | Redistributed here? |
|---|---|---|---|
| Whisper-Hindi2Hinglish-Swift by Oriserve | `MyApp/Resources/HinglishLive.bundle/` | Apache License 2.0 | Yes, **modified** (converted to Core ML) |
| OpenAI Whisper (`whisper-base`, the base model of the above) | inside the same bundle | MIT | Yes, as part of the fine-tuned model |
| speakerkit-coreml by Argmax | `MyApp/Resources/SpeakerModels.bundle/` (except `background_mean.json`) | CC BY 4.0 | Yes, unmodified |
| ↳ WeSpeaker ResNet34-LM speaker embedder | `speaker_embedder/pyannote-v3/` | CC BY 4.0 | Yes, as part of speakerkit-coreml |
| ↳ pyannote segmentation-3.0 | `speaker_segmenter/pyannote-v3/` | MIT | Yes, as part of speakerkit-coreml |
| ↳ VBx PLDA (BUT Speech@FIT) | `speaker_clusterer/pyannote-v4/` | Apache License 2.0 (VBx); CC BY 4.0 (pyannote community-1) | Yes, as part of speakerkit-coreml |
| WhisperKit by Argmax | Swift package dependency | MIT | No (fetched by Swift Package Manager) |
| whisperkittools by Argmax | conversion tool | MIT | No (used to make the Core ML files) |
| Whisper-Hindi2Hinglish-Prime by Oriserve, Core ML build by nitinh | downloaded by the app at runtime | Apache License 2.0 | No |

## Whisper-Hindi2Hinglish-Swift (Oriserve)

- **Work:** Whisper-Hindi2Hinglish-Swift, a fine-tune of `openai/whisper-base` for romanized Hinglish.
- **Author:** Oriserve.
- **Source:** <https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Swift>
- **License:** Apache License 2.0. The full text is at the end of this file. The upstream repository has no NOTICE file.
- **Location:** `MyApp/Resources/HinglishLive.bundle/`

### Modifications

The files in `HinglishLive.bundle` were changed from the original as follows:

1. **Added `alignment_heads`.** Oriserve's `generation_config.json` has no `alignment_heads`. To allow the conversion, the values from `openai/whisper-base` were added. They are used only for word timestamps, which the app doesn't use.
2. **Converted to Core ML.** The model was converted with [argmaxinc/whisperkittools](https://github.com/argmaxinc/whisperkittools). The result is `MelSpectrogram.mlmodelc`, `AudioEncoder.mlmodelc` and `TextDecoder.mlmodelc`, with fp16 weights.
3. **JSON files copied unchanged.** `config.json`, `tokenizer.json`, `tokenizer_config.json`, `special_tokens_map.json` and `added_tokens.json` are byte-identical copies from the upstream repository.

`HinglishLive.bundle/SOURCE.txt` records the same information next to the files.

## OpenAI Whisper

- **Work:** Whisper. `openai/whisper-base` is the base model of Whisper-Hindi2Hinglish-Swift.
- **Source:** <https://github.com/openai/whisper>
- **Paper:** Radford, Kim, Xu, Brockman, McLeavey & Sutskever, *Robust Speech Recognition via Large-Scale Weak Supervision* (2022), arXiv:2212.04356.
- **License:** MIT. The text below is from <https://github.com/openai/whisper/blob/main/LICENSE>.

```text
MIT License

Copyright (c) 2022 OpenAI

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## speakerkit-coreml (Argmax)

- **Work:** speakerkit-coreml, Core ML conversions of speaker-diarization models used by SpeakerKit.
- **Author:** Argmax, Inc.
- **Source:** <https://huggingface.co/argmaxinc/speakerkit-coreml>
- **License:** Creative Commons Attribution 4.0 International (CC BY 4.0), <https://creativecommons.org/licenses/by/4.0/>.
- **Location:** `MyApp/Resources/SpeakerModels.bundle/`

These files from speakerkit-coreml are redistributed **without modification**:

- `speaker_embedder/pyannote-v3/W8A16/` (`SpeakerEmbedder.mlmodelc`, `SpeakerEmbedderPreprocessor.mlmodelc`, `README.txt`)
- `speaker_segmenter/pyannote-v3/W8A16/` (`SpeakerSegmenter.mlmodelc`, `README.txt`)
- `speaker_clusterer/pyannote-v4/W32A32/` (`PldaProjector.mlmodelc`, `README.txt`)

Argmax made these files by converting the upstream models listed below to Core ML and quantizing them (W8A16 means 8-bit weights and 16-bit activations; W32A32 means full precision). Argmax's own `README.txt` license pointers are kept beside each model.

Two files in `SpeakerModels.bundle` are this project's own, not Argmax's:

- `background_mean.json`, the centering vector the app uses in PLDA space;
- `SOURCE.txt`.

### WeSpeaker ResNet34-LM (speaker embedder)

- **Work:** `wespeaker-voxceleb-resnet34-LM`, a speaker-embedding model by the [WeSpeaker](https://github.com/wenet-e2e/wespeaker) project, trained on VoxCeleb. It is packaged for pyannote.audio as [pyannote/wespeaker-voxceleb-resnet34-LM](https://huggingface.co/pyannote/wespeaker-voxceleb-resnet34-LM).
- **License:** CC BY 4.0, <https://creativecommons.org/licenses/by/4.0/>. WeSpeaker's VoxCeleb models follow the dataset's license: [model license](https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md#model-license).
- **Changes:** Core ML conversion and W8A16 quantization by Argmax. No further changes here.
- **Papers:**
  - Wang et al., *Wespeaker: A research and production oriented speaker embedding learning toolkit* (ICASSP 2023).
  - Bredin, *pyannote.audio 2.1 speaker diarization pipeline: principle, benchmark, and recipe* (Interspeech 2023).

### pyannote segmentation-3.0 (speaker segmenter)

The current app code bundles this model but doesn't use it.

- **Work:** [pyannote/segmentation-3.0](https://huggingface.co/pyannote/segmentation-3.0).
- **Changes:** Core ML conversion and W8A16 quantization by Argmax. No further changes here.
- **Papers:**
  - Plaquet & Bredin, *Powerset multi-class cross entropy loss for neural speaker diarization* (Interspeech 2023).
  - Bredin, *pyannote.audio 2.1 speaker diarization pipeline: principle, benchmark, and recipe* (Interspeech 2023).
- **License:** MIT. The text below is from <https://huggingface.co/pyannote/segmentation-3.0/blob/main/LICENSE>.

```text
MIT License

Copyright (c) 2023 CNRS

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### VBx PLDA (speaker clusterer)

- **Work:** the PLDA model from [VBx](https://github.com/BUTSpeechFIT/VBx) by the BUT Speech@FIT group, as shipped in [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1).
- **License:** Apache License 2.0, according to the VBx README; the full text is at the end of this file. pyannote/speaker-diarization-community-1 is under CC BY 4.0.
- **Changes:** Core ML conversion (W32A32) by Argmax. No further changes here.
- **Paper:** Landini, Profant, Diez & Burget, *Bayesian HMM clustering of x-vector sequences (VBx) in speaker diarization: theory, implementation and analysis on standard tasks* (Computer Speech & Language 71, 2022).

## WhisperKit (Argmax)

WhisperKit is a Swift Package Manager dependency. It isn't stored in this repository, but it is linked into the app.

- **Source:** <https://github.com/argmaxinc/WhisperKit>
- **License:** MIT. The text below is from <https://github.com/argmaxinc/WhisperKit/blob/main/LICENSE>.

```text
MIT License

Copyright (c) 2024 argmax, inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## whisperkittools (Argmax)

whisperkittools was used to convert Whisper-Hindi2Hinglish-Swift to Core ML. It is not included in this repository.

- **Source:** <https://github.com/argmaxinc/whisperkittools>
- **License:** MIT. The text below is from <https://github.com/argmaxinc/whisperkittools/blob/main/LICENSE>.

```text
MIT License

Copyright (c) 2024 Argmax, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Whisper-Hindi2Hinglish-Prime (not redistributed)

The app downloads this larger model at runtime. It is not part of this repository.

- **Core ML files:** from [nitinh/whisperkit-hinglish-coreml](https://huggingface.co/nitinh/whisperkit-hinglish-coreml), an Apache-2.0 conversion of [Oriserve/Whisper-Hindi2Hinglish-Prime](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Prime) with 4-bit mixed-bit palettization.
- **Base model:** Oriserve's Prime is Apache-2.0 and fine-tuned from `openai/whisper-large-v3`.
- **Tokenizer files:** downloaded from Oriserve's repository.

## Apache License 2.0

The text below is from <https://www.apache.org/licenses/LICENSE-2.0.txt>.

```text

                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright [yyyy] [name of copyright owner]

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
```
