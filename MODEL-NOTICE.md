# BirdNET v2.4 model notice

The BirdNET acoustic model, location/season model, associated labels and
converted model artifacts are licensed under **Creative Commons
Attribution-NonCommercial-ShareAlike 4.0 International (CC BY-NC-SA 4.0)**.
They are not covered by the application source-code license.

Original creators: Stefan Kahl and the BirdNET team, Cornell Lab of Ornithology
and Chemnitz University of Technology.

Original work and model distribution:
https://github.com/birdnet-team/BirdNET-Analyzer

License and full terms:
https://creativecommons.org/licenses/by-nc-sa/4.0/
The full license is included as `Resources/CC-BY-NC-SA-4.0.txt` and in the app.

Suggested citation: Kahl, S., Wood, C. M., Eibl, M., & Klinck, H. (2021).
BirdNET: A deep learning solution for avian diversity monitoring.
Ecological Informatics, 61, 101236.
https://doi.org/10.1016/j.ecoinf.2021.101236

## Changes in this distribution

The supplied v2.4 Keras and SavedModel exports were converted to unquantized
FP32 Core ML ML Programs. The acoustic STFT/mel frontend and metadata
positional encoding are executed with equivalent Swift/Accelerate operations.
The acoustic network and metadata dense network retain their learned weights
and their single output sigmoid; no retraining or label reordering was done.
The unusual real-component STFT cast is preserved, not replaced by magnitude.
Conversion code and provenance/checksums are supplied with this repository:
https://github.com/joelhawksley/birdnet-apple-watch

## Distribution obligations

- Use the models only for noncommercial purposes. A private repository does
  not grant commercial rights.
- Retain attribution, copyright/license notices, the license link, and an
  indication of modifications when sharing the models or adaptations.
- Share adapted model material under CC BY-NC-SA 4.0 as required by the license.
  Do not impose additional legal or technological restrictions inconsistent
  with recipients' licensed rights. Review distribution-channel/DRM terms
  before distributing a signed application, including through an app store.
- Do not imply endorsement by BirdNET or its creators.

This is an independent, unofficial app. Predictions can be incorrect; model
scores are not calibrated probabilities. No warranty is provided. Review the
full license and any notices accompanying your source exports before
redistribution; obtain separate permission for uses outside this license.
