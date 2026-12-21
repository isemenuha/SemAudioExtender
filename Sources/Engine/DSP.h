#pragma once
#include "Bridge.h"

typedef struct BridgeDSP BridgeDSP;
BridgeDSP *BridgeDSPCreate(double rate);
void BridgeDSPDestroy(BridgeDSP *dsp);
void BridgeDSPConfigure(BridgeDSP *dsp, BridgeSettings settings);
void BridgeDSPProcess(BridgeDSP *dsp, float *left, float *right);
