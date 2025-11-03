#!/usr/bin/env wolframscript
(* ::Package:: *)


(* ::Title:: *)
(*HF Induction Welding a \.80\.94 Para-tactic Notebook*)
(*REV: r14 *)

SetDirectory[$InitialDirectory];
outDir  = FileNameJoin[{$InitialDirectory, "output"}];
ckptDir = FileNameJoin[{$InitialDirectory, "checkpoints"}];

(* ::Input::Initialization:: *)

$Line=0; 
$HistoryLength=0;
ClearSystemCache[];
$Assumptions=True;
$ContextPath={"System`","Global`"};

(* ::Section:: *)

(* STEP 0 ##################################################### *)

(* STEP 0: Kernel Setup & Global Options*)

Print["STEP 0 : Kernel Setup & Global Options"];

(* ::Input::Initialization:: *)
(* ===Run Mode Switch===*)
runMode="preview";   (*"preview" or "accurate"*)

If[!ValueQ[userSeed],userSeed=493978542];
SeedRandom[userSeed];

(*How aggressive each mode is*)
profiles=<|
"preview"-><|
"yUpScale"->0.30,                                           (*trims far-field air*)
"yDownScale"->0.30,"bboxPad"->0.03,(*air box padding*)
"maxCellWorkB"->8.*^-4,                             (*workpiece boundary*)
"maxCellAirB"->8.*^-4,                                (*air boundary*)
"maxCellWorkVol"->8.*^-4,                         (*workpiece solid (Step 14 tag)*)
"maxCellCoilVol"->2.*^-3,                         (*coil solid*)
"maxCellAirVol"->4.*^-4,                           (*AIR volume mesh (Step 14)*)
"J0"->3.*^7,                                                       (*slightly lower for coarse stability*)
"meshOrder"->1,                                                (*linear tets*)
"gaugeGamma"->1.*^-8                                      (*EM gauge stabilization*)
|>,
"accurate"-><|
"yUpScale"->1.00,                                            (*full axial window*)
"yDownScale"->1.00,
"bboxPad"->0.05,
"maxCellWorkB"->3.*^-4,
"maxCellAirB"->5.*^-5,
"maxCellWorkVol"->4.*^-6,
"maxCellCoilVol"->1.*^-3,
"maxCellAirVol"-> 8.*^-6,                           (*finer AIR volume mesh*)
"J0"->5.*^7,                                                         (*nominal drive*)
"meshOrder"->2,
"gaugeGamma"->1.*^-8
|>
|>;

cfg=profiles[runMode];

param[name_]:=cfg[name];  (*convenience accessor*)

(* ===  ===*)

Needs["NDSolve`FEM`"];

If[!TrueQ[$FrontEnd === Null],
  Quiet@Check[
    SetOptions[$FrontEndSession, PrintingStyleEnvironment -> "Working"],
    Null
  ]
];


(* ::Section:: *)

(* STEP 1 ##################################################### *)

(* STEP 1: Case Parameters*)
Print["STEP 1 : Case Parameters"];

(* ::Input::Initialization:: *)
od  = 0.060;               (* outer diameter [m] *)
h   = 0.003;                (* wall thickness [m] *)
ri0 = od/2 - h;      (* inner radius [m] *)
ro0 = od/2;               (* outer radius [m] *)
yUp   = 0.20; 
yDown = 0.12; 
yMin = -yUp; 
yMax = yDown;

(*original yUp,yDown are your \[OpenCurlyDoubleQuote]nominal\[CloseCurlyDoubleQuote] inputs*)
yMin=-param["yUpScale"]*yUp;
yMax=param["yDownScale"]*yDown;

Print["STEP 1 : [CONFIG] runMode=",runMode,"  yMin=",N[yMin],"  yMax=",N[yMax]];

veeAngleDeg = 3.0; 
veeAngle = veeAngleDeg Degree;
g0 = ro0*veeAngle/2;
yVeeStart = -0.08;

g[y_] := Piecewise[{{g0, y <= yVeeStart}, {g0*(y - 0)/(yVeeStart - 0), yVeeStart < y < 0}, {0, y >= 0}}];

springBackAmp = 0.25; ySB = -0.04; wSB = 0.02;
gSB[y_] := g[y]*(1 + springBackAmp*Exp[-((y - ySB)^2)/(2 wSB^2)]);
useSpringBack = True; gEff[y_] := If[useSpringBack, gSB[y], g[y]];


(* ::Section:: *)

(* STEP 2 ##################################################### *)

(* STEP 2: Kinematics Baseline (placeholders for r(y), \[CapitalIHat]\[PlusMinus](y))*)
Print["STEP 2 : Kinematics Baseline"];

(* ::Input::Initialization:: *)
rOuter[y_] := ro0;
alpha[y_]  := If[rOuter[y] > 0, gEff[y]/rOuter[y], 0];
rInner[y_] := rOuter[y] - h;

paramToXYZ[\[CapitalIDoubleDot]\.81_, \[CapitalIDoubleDot]\.86_, y_] := Module[{r = rInner[y] + \[CapitalIDoubleDot]\.81*h}, {r*Cos[\[CapitalIDoubleDot]\.86], y, r*Sin[\[CapitalIDoubleDot]\.86]}];
phiMin[y_] := alpha[y]; phiMax[y_] := 2*Pi - alpha[y];


(* ::Section:: *)

(* STEP 3 ##################################################### *)

(* STEP 3: Coil & Impeder Geometry (surfaces for preview)*)
Print["STEP 3 : Coil & Impeder Geometry"];

(* ::Input::Initialization:: *)
coilRmaj = 0.035; coilRsec = 0.004; yCoilCtr = -0.03;
torusXYZ[u_, v_] := Module[{R = coilRmaj, r2 = coilRsec},
  {(R + r2*Cos[v]) * Cos[u], yCoilCtr + r2*Sin[v], (R + r2*Cos[v]) * Sin[u]}
];
impederR = ri0 - 0.0015; impederRegion = Cylinder[{{0, yMin, 0}, {0, 0, 0}}, impederR];


(* ::Section:: *)

(* STEP 4 ##################################################### *)

(* STEP 4: Regions (symbolic regions; outlines & membership)*)
Print["STEP 4 : Regions (symbolic regions; outlines & membership)"];

(* ::Input::Initialization:: *)
(*Step 4\[LongDash]air hold-all region,symbolic only*)
bboxPad=param["bboxPad"];

(*symmetry half-model:x>=0*)
xMin=0.0;
xMax=ro0+bboxPad;

(*z symmetric about 0*)
zMax=ro0+bboxPad;
zMin=-zMax;

(*small axial buffer to avoid Dirichlet overlap,keep your values*)
yBuf=0.02;

airBox=Cuboid[{xMin,yMin-yBuf,zMin},{xMax,yMax+yBuf,zMax}];

(*x>=0 as a half-space clip,with explicit bounds context*)
halfSpace=ImplicitRegion[
x>=0,
{{x,xMin,xMax},{y,yMin-yBuf,yMax+yBuf},{z,zMin,zMax}}
];

airRegion=RegionIntersection[airBox,halfSpace];

Print["[STEP 4] airRegion ready. x\[Element][",N[xMin],",",N[xMax],
"]  y\[Element][",N[yMin-yBuf],",",N[yMax+yBuf],
"]  z\[Element][",N[zMin],",",N[zMax],"]"]

workpieceRegion = ParametricRegion[
  With[{\[CapitalIDoubleDot]\.86 = phiMin[y] + u*(phiMax[y] - phiMin[y])}, paramToXYZ[\[CapitalIDoubleDot]\.81, \[CapitalIDoubleDot]\.86, y]],
  {{\[CapitalIDoubleDot]\.81, 0, 1}, {u, 0, 1}, {y, yMin, yMax}}
];


(* ::Section:: *)

(* STEP 5 ##################################################### *)

(* STEP 5: FAST Geometry Preview (surface-only)*)
Print["STEP 5 : FAST Geometry Preview (surface-only)"];

(* ::Input::Initialization:: *)
(* Adjust params *)
bboxPad=param["bboxPad"];
xMax=ro0+bboxPad;xMin=0.;
zMax=ro0+bboxPad;zMin=-zMax;

(* Nominal step 5 *)
airOutlineB = BoundaryDiscretizeRegion[airRegion, MaxCellMeasure -> 0.005];
airG = Graphics3D[{LightGray, Opacity[0.08], EdgeForm[Gray], airOutlineB}];

stripOuter = ParametricPlot3D[With[{\[CapitalIDoubleDot]\.86 = phiMin[y] + u*(phiMax[y] - phiMin[y])}, paramToXYZ[1, \[CapitalIDoubleDot]\.86, y]],
  {u, 0, 1}, {y, yMin, yMax}, Mesh -> None, PlotStyle -> Directive[Orange, Opacity[0.70]], PerformanceGoal -> "Speed"];

stripInner = ParametricPlot3D[With[{\[CapitalIDoubleDot]\.86 = phiMin[y] + u*(phiMax[y] - phiMin[y])}, paramToXYZ[0, \[CapitalIDoubleDot]\.86, y]],
  {u, 0, 1}, {y, yMin, yMax}, Mesh -> None, PlotStyle -> Directive[Orange, Opacity[0.25]], PerformanceGoal -> "Speed"];

coilSurf = ParametricPlot3D[torusXYZ[u, v], {u, 0, 2 Pi}, {v, -Pi, Pi}, Mesh -> None, PlotStyle -> Directive[Blue, Opacity[0.60]], PerformanceGoal -> "Speed"];

impederG = Graphics3D[{Directive[Darker@Green, Opacity[0.60]], impederRegion}];

g1 = Show[airG, stripOuter, stripInner, coilSurf, impederG, Boxed -> False, Lighting -> "Neutral",ViewPoint -> {1.8, -2.2, 1.1}, ImageSize -> Large, PlotRange -> All];

(* Save/Display image *)
Export[FileNameJoin[{outDir, "s5-assembly.png"}], g1, ImageResolution -> 192];
g1
Delete[g1];


(* ::Section:: *)

(* STEP 6 ##################################################### *)

(* STEP 6: Air Mesh (Boundary -> Volume)*)
Print["STEP 6 : Air Mesh (Boundary -> Volume)"];

(* ::Input::Initialization:: *)
Clear[x, y, z];
rMax = ro0; pad = 0.05;
box2 = Cuboid[{-rMax - pad, yMin - 0.02, -rMax - pad}, {+rMax + pad, yMax + 0.02, +rMax + pad}];
halfSpace2 = HalfSpace[{1, 0, 0}, 0];
airRegionSym = RegionIntersection[box2, halfSpace2];
airBoundary = DiscretizeRegion[airRegionSym, MaxCellMeasure -> 0.001];
mesh = ToElementMesh[airBoundary, MeshOrder -> 1];

airMesh = mesh;

(* Optional but recommended: persist so later steps can reload even if symbols are local *)
airMeshPath = FileNameJoin[{outDir, "s6-airmesh.mx"}];
DumpSave[airMeshPath, airMesh];

(* ::Section:: *)

(* STEP 7 ##################################################### *)

(* STEP 7: Mesh Preview*)
Print["STEP 7 : Mesh Preview"];

(* ::Input::Initialization:: *)
g1= airMesh["Wireframe"];

(* Save/Display image *)
Export[FileNameJoin[{outDir, "s7-airmesh.png"}], g1, ImageResolution -> 192];
g1
Delete[g1];


(* ::Section:: *)

(* STEP 8 ##################################################### *)

(* STEP 8: Diagnostics Plots (Vee profile & \[CapitalIHat]\[PlusMinus](y))*)
Print["STEP 8 : Diagnostics Plots"];

(* ::Input::Initialization:: *)
g1 =Plot[Evaluate@{g[y], gEff[y]}, {y, yMin, 0},PlotLegends -> Placed[{"g(y) base", "g(y) with spring-back"}, {0.75, 0.2}],Frame -> True, FrameLabel -> {"y [m]", "half opening at outer surface [m]"}, ImageSize -> 500
];

(* Save/Display image *)
Export[FileNameJoin[{outDir, "s8-veeprofile.png"}], g1, ImageResolution -> 192];
g1
Delete[g1];

g1 = Plot[Evaluate@{alpha[y]}, {y, yMin, 0},Frame -> True, FrameLabel -> {"y [m]", "\[CapitalIHat]\[PlusMinus](y) [rad]"}, ImageSize -> 500
];

(* Save/Display image *)
Export[FileNameJoin[{outDir, "s8-Ipmy.png"}], g1, ImageResolution -> 192];
g1
Delete[g1];

(* ::Section:: *)

(* STEP 9 ##################################################### *)

(* STEP 9: Workpiece Volume Mesh (shortened upstream for speed)*)
Print["STEP 9 : Workpiece Volume Mesh"];

previewMode = True; yUpShort = If[previewMode, Min[0.06, yUp], yUp]; yMinShort = -yUpShort;
workpieceRegionShort = ParametricRegion[With[{\[CapitalIDoubleDot]\.86 = phiMin[y] + u*(phiMax[y] - phiMin[y])}, paramToXYZ[\[CapitalIDoubleDot]\.81, \[CapitalIDoubleDot]\.86, y]],
  {{\[CapitalIDoubleDot]\.81, 0, 1}, {u, 0, 1}, {y, yMinShort, yMax}}];

Print["[STEP 9] : BoundaryDiscretizeRegion"];
workBoundary = BoundaryDiscretizeRegion[workpieceRegionShort, MaxCellMeasure -> 0.0008];

SeedRandom[424242]; 

Print["[STEP 9] : ToElementMesh"];
workMesh=ToElementMesh[workBoundary,MeshOrder->1];

Print["[STEP 9] : Save/Display graphics"];
(* Save/Display image *)
g1 = workMesh["Wireframe"];
Export[FileNameJoin[{outDir, "s9-workpiece.png"}], g1, ImageResolution -> 192];
g1
Delete[g1];

(* ::Section:: *)

(* STEP 10 #################################################### *)

(* STEP 10: Region Tags & Material Associations*)
Print["STEP 10 : Region Tags & Material Associations"];

regionTags = <|"Air"->1, "Workpiece"->2, "Impeder"->3|>;
mu0 = 4 Pi*10^-7; sigmaSteel0 = 6.0*10^6; muSteelEff0 = 200.*mu0; lambdaSteel0 = 35.; cvSteel0 = 3.8*10^6;
muFerrite = 1800.*mu0; sigmaAir = 0.;
materials = <|
  1 -> <|"Name"->"Air", "sigma"->sigmaAir, "mu"->mu0|>,
  2 -> <|"Name"->"Steel", "sigma"->sigmaSteel0, "mu"->muSteelEff0, "lambda"->lambdaSteel0, "cv"->cvSteel0|>,
  3 -> <|"Name"->"Ferrite", "sigma"->0., "mu"->muFerrite|>
|>;
materials

(* ::Section:: *)

(* STEP 11 #################################################### *)

(* STEP 11: Maxwell PDE Skeleton (time-harmonic vector potential)*)
Print["STEP 11 : Maxwell PDE Skeleton"];

(* ::Input::Initialization:: *)
freq = 250000.; \[CapitalIDoubleDot]\.89 = 2 Pi*freq; I\[CapitalIDoubleDot]\.89 = I*\[CapitalIDoubleDot]\.89;
JcoilAmp = 1.0e7;
Jcoil[x_, y_, z_] := Module[{R=coilRmaj, r2=coilRsec, yc=yCoilCtr, rc=Sqrt[x^2+z^2]},
  With[{d = Sqrt[(rc - R)^2 + (y - yc)^2]},
    JcoilAmp * Exp[-(d/(2 r2))^2] * {-z/Max[rc,10^-6], 0, x/Max[rc,10^-6]}
  ]
];
Clear[A];
maxwellOperator[Avec_] := Inactive[Div][ (1/mu0) Inactive[Curl][Avec, {x,y,z}], {x,y,z}] + I\[CapitalIDoubleDot]\.89*sigmaAir*Avec - Jcoil[x,y,z];
"Maxwell skeleton ready"


(* ::Section:: *)

(* STEP 12 #################################################### *)

(* STEP 12: Sanity Render \[AHat]\.80\.94 All Meshes & Surfaces Together*)
Print["STEP 12 : Sanity Render"];

g1 = Show[
  Graphics3D[
    {LightGray, Opacity[0.08], EdgeForm[Gray],
     BoundaryDiscretizeRegion[airRegion, MaxCellMeasure -> 0.01]}
  ],
  workMesh["Wireframe"],
  coilSurf,
  Graphics3D[{Directive[Darker@Green, Opacity[0.6]], impederRegion}],
  Boxed -> False, Lighting -> "Neutral",
  ViewPoint -> {1.8, -2.2, 1.1},
  ImageSize -> Large, PlotRange -> All
];

(* Save/Display image *)
Export[FileNameJoin[{outDir, "s12-sanity-render.png"}], g1, ImageResolution -> 192];
g1
Delete[g1];

(* ::Section:: *)

(* STEP 13 #################################################### *)

(* STEP 13: Workpiece Volume Region (explicit) and Preview*)
Print["STEP 13 : Workpiece Volume Region"];

(* ::Input::Initialization:: *)
previewMode = True; yUpShort = If[previewMode, Min[0.06, yUp], yUp]; yMinShort = -yUpShort;
workpieceVolume = ParametricRegion[With[{\[CapitalIDoubleDot]\.86 = phiMin[y] + u*(phiMax[y] - phiMin[y])}, paramToXYZ[\[CapitalIDoubleDot]\.81, \[CapitalIDoubleDot]\.86, y]],
  {{\[CapitalIDoubleDot]\.81, 0, 1}, {u, 0, 1}, {y, yMinShort, yMax}}];
workpieceOutline = BoundaryDiscretizeRegion[workpieceVolume, MaxCellMeasure -> 0.0008];

g1 = Graphics3D[{Orange, Opacity[0.4], workpieceOutline}, Boxed -> False, ImageSize -> Large];

(* Save/Display image *)
Export[FileNameJoin[{outDir, "s13-workpiece-vol.png"}], g1, ImageResolution -> 192];
g1
Delete[g1];

(* ############################################################ *)
(* end of Step 13 *)

 Print["Saving checkpoint at step 13"]
 savePath = FileNameJoin[{ckptDir, "s13-checkpoint.mx"}];

 keepNames = Select[
  Names["Global`*"],
  ! StringMatchQ[#, "In*"|"Out*"|"$*"|"*Preview*"|"g*"|"*memQ*"|"*distFun*"|"*sizeFun*"] &
 ];
 syms = ToExpression /@ keepNames;

 Block[{$HistoryLength = 0},              (* avoid huge In/Out history *)
  DumpSave[savePath, syms]               (* pass the SYMBOL LIST *)
 ];
 Print["Saved checkpoint at step 13"]

(* ############################################################ *)

(* ::Section:: *)

(* STEP 14 #################################################### *)

(* STEP 14: Combined Domain Mesh (air \[AHat]\.88\.aa workpiece) and Cell Tagging*)

(* =========================
   STEP 14 : Combined Domain Mesh
   Requirements already set by prior steps:
     - airRegion            (* Step 4 *)
     - airMesh              (* Step 6/7, a 3D ElementMesh *)
     - workpieceVolume      (* Step 13, a Region *)
     - outDir               (* Step 0/1 *)
     - maxCellAir           (* numeric *)
     - maxCellWorkB         (* numeric *)
   This block:
     - Audits inputs safely
     - Extracts tetra nodes without dumping arrays
     - Classifies AIR vs STEEL by barycenter with tolerance
     - Optionally refines with a sizing function
     - Rebuilds a mesh that embeds MeshElementMarker
     - Writes a preview image and saves the mesh
   ========================= *)

  Print["STEP 14 : Combined Domain Mesh"];

  Block[{$PrePrint = (Short[#, 3] &)},

  (* ---- Helpers ---- *)
  ClearAll[auditMesh, safeTetNodeLists];

  auditMesh[m_, name_] := Module[
    {isSet = ValueQ[m], isEMQ = False, counts, fallback},
    If[!isSet, Return@Print["[AUDIT] ", name, ": NOT SET"]];
    isEMQ = Head[m] === ElementMesh;
    If[isEMQ,
      counts = Quiet@Check[Table[MeshCellCount[m, d], {d, 0, 3}], $Failed];
      If[counts === $Failed || !VectorQ[counts, IntegerQ],
        fallback = Table[Length@Quiet@Check[MeshCells[m, d], {}], {d, 0, 3}];
        counts = fallback;
      ];
      Print["[AUDIT] ", name, ": ElementMesh cells {0,1,2,3} = {",
        counts[[1]], ", ", counts[[2]], ", ", counts[[3]], ", ", counts[[4]], "}"];
      ,
      Print["[AUDIT] ", name, ": Head=", ToString@Head[m], "  RegionQ=",
        Quiet@Check[RegionQ[m], False]]
    ];
  ];

  ClearAll[safeTetNodeLists];
  safeTetNodeLists[em_ElementMesh] := Module[{els = em["MeshElements"]},
    If[!ListQ[els] || els === {}, {}, Join @@ (els[[All, 1]])]
  ];

  (* ---- Audit inputs expected from earlier steps ---- *)
  auditMesh[airMesh, "airMesh"];
  If[ValueQ[workpieceVolume], Print["[AUDIT] workpieceVolume RegionQ=", RegionQ[workpieceVolume]]];

  (* ---- Validate inputs ---- *)
  If[!(ValueQ[airMesh] && Head[airMesh] === ElementMesh),
    Print["[STEP 14] airMesh is not an ElementMesh at this point."]; Abort[]
  ];
  If[MeshCellCount[airMesh, 3] == 0,
    Print["[STEP 14] airMesh has zero 3D cells. Revisit Step 6 or reduce maxCellAir."]; Abort[]
  ];
  If[!(ValueQ[workpieceVolume] && RegionQ[workpieceVolume]),
    Print["[STEP 14] workpieceVolume missing or not a Region."]; Abort[]
  ];

  (* ---- Extract tetra nodes safely ---- *)
  coords   = airMesh["Coordinates"];
  tetNodes = safeTetNodeLists[airMesh];
  If[tetNodes === {},
    Print["[STEP 14] No 3D tetra cells present in airMesh."]; Abort[]
  ];

  (* ---- Classify tets by barycenter with a small boundary tolerance ---- *)
  tetBary = Mean /@ (coords[[#]] & /@ tetNodes);
  tol  = 1.*^-6;
  memQ = RegionMember[workpieceVolume];
  inside = Map[Function[p, memQ[p] || RegionDistance[workpieceVolume, p] <= tol], tetBary];

  (* 1 = AIR, 2 = STEEL *)
  markers = If[TrueQ@# , 2, 1] & /@ inside;

  (* Counts *)
  markerCounts = Counts[markers];
  airCount   = Lookup[markerCounts, 1, 0];
  steelCount = Lookup[markerCounts, 2, 0];
  Print["[STEP 14] Initial markers: AIR=", airCount, "  STEEL=", steelCount];

  (* ---- Initialize combinedMesh before any refinement ---- *)
  combinedMesh = airMesh;

  Print["[STEP 14] RefineMesh"];
  (* ---- Optional refinement that honors sizing knobs ---- *)
  If[ValueQ[maxCellAir] && ValueQ[maxCellWorkB],
    sizeFun = Function[{x, y, z}, If[memQ[{x, y, z}], maxCellWorkB, maxCellAir]];
    combinedMesh = Quiet@Check[
      RefineMesh[combinedMesh, MaxCellMeasure -> sizeFun],
      combinedMesh
    ];
  ];

  Print["[STEP 14] Validate mesh"];
  (* ---- Validate combined mesh ---- *)
  If[Head[combinedMesh] =!= ElementMesh || MeshCellCount[combinedMesh, 3] == 0,
    Print["[STEP 14] Combined mesh invalid after refine."]; Abort[]
  ];

  Print["[STEP 14] Recompute nodes"];
  (* ---- Recompute nodes, barycenters, and markers on refined mesh ---- *)
  cCoords   = combinedMesh["Coordinates"];
  cTetNodes = safeTetNodeLists[combinedMesh];
  If[cTetNodes === {}, Print["[STEP 14] No 3D tets after refine."]; Abort[]];

  Print["[STEP 14] cBary"];
  cBary   = Mean /@ (cCoords[[#]] & /@ cTetNodes);
  cInside = Map[Function[p, memQ[p] || RegionDistance[workpieceVolume, p] <= tol], cBary];
  cMarkers = If[TrueQ@# , 2, 1] & /@ cInside;

  Print["[STEP 14] Guard markers"];
  (* Guard: markers and tets must match 1:1 *)
  If[Length[cMarkers] =!= Length[cTetNodes],
    Print["[STEP 14] ERROR: marker length (", Length[cMarkers],
        ") != number of tets (", Length[cTetNodes], "). Aborting."];
    Abort[];
  ];

  Print["[STEP 14] TetrahedronElement"];
  (* ---- Rebuild a mesh that embeds MeshElementMarker ---- *)
  combinedMesh = ElementMesh[
    cCoords,
    { TetrahedronElement[cTetNodes], "MeshElementMarker" -> cMarkers }
  ];

  finalCounts = Counts[cMarkers];
  Print["[STEP 14] Final 3D cells: ", MeshCellCount[combinedMesh, 3]];
  Print["[STEP 14] Final markers: ", finalCounts];

  (* ---- Quick preview image with steel hinted in red ---- *)
  Module[{steelIdx, g},
    steelIdx = Pick[Range[Length[cTetNodes]], cMarkers, 2];
    g = Show[
      {
        combinedMesh["Wireframe"],
        Graphics3D[
          Table[
            {Red, Opacity[0.25], Tetrahedron[cCoords[[cTetNodes[[i]]]]]},
            {i, steelIdx}
          ]
        ]
      },
      Boxed -> False, Lighting -> "Neutral", PlotRange -> All, ImageSize -> Large
    ];
    Quiet@Check[
      Export[FileNameJoin[{outDir, "s14-combined-preview.png"}], g, ImageResolution -> 192],
      Null
    ];
  ];

  (* ---- Summary stats with fractions ---- *)
  counts    = Counts[cMarkers];
  nElem     = Total[Values[counts]];
  tagCounts = SortBy[Normal[counts], First];
  fractions = Association@Map[# -> N[counts[#]/nElem] &, Keys[counts]];

  Print["[STEP 14] Summary: nElem=", nElem, "  tagCounts=", tagCounts, "  fractions=", fractions];

  Print["[STEP 14] Done."];

(* ############################################################ *)
(* end of Step 14 *)

 Print["Saving checkpoint at step 14"]
 savePath = FileNameJoin[{ckptDir, "s14-checkpoint.mx"}];

 keepNames = Select[
  Names["Global`*"],
  ! StringMatchQ[#, "In*"|"Out*"|"$*"|"*Preview*"|"g*"|"*memQ*"|"*distFun*"|"*sizeFun*"] &
 ];
 syms = ToExpression /@ keepNames;

 Block[{$HistoryLength = 0},              (* avoid huge In/Out history *)
  DumpSave[savePath, syms]               (* pass the SYMBOL LIST *)
 ];
 Print["Saved checkpoint at step 14"]

 ]; (* step 14 : Block[{$PrePrint = (Short[#, 3] &)}, *)

(* ############################################################ *)

(* ::Input::Initialization:: *)

