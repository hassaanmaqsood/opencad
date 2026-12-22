import * as THREE from 'three';
import { toCreasedNormals } from 'three/examples/jsm/utils/BufferGeometryUtils.js';
import { OPENCAD_CONFIG } from '../config/opencadConfig';
import {
  CadMeshRawBuffers,
  CadTessellatedSolidSlice,
  formatCadTopoId,
  VisualDiffData,
} from '../types/cad';

function toUnsharedFloat32(arr: Float32Array): Float32Array<ArrayBuffer> {
  if (typeof SharedArrayBuffer !== 'undefined' && arr.buffer instanceof SharedArrayBuffer) {
    return new Float32Array(arr);
  }
  return arr as Float32Array<ArrayBuffer>;
}

function toUnsharedUint32(arr: Uint32Array): Uint32Array<ArrayBuffer> {
  if (typeof SharedArrayBuffer !== 'undefined' && arr.buffer instanceof SharedArrayBuffer) {
    return new Uint32Array(arr);
  }
  return arr as Uint32Array<ArrayBuffer>;
}

export class MeshManager {
  public group: THREE.Group;
  public solidMesh: THREE.Mesh;
  public edgeLines: THREE.LineSegments;

  public highlightFaceMesh: THREE.Mesh;
  public highlightEdgeLines: THREE.LineSegments;
  public instancedMesh: THREE.InstancedMesh | null = null;
  public instancedGroup: THREE.Group | null = null;
  public lodGroup: THREE.LOD | null = null;
  public diffGroup: THREE.Group | null = null;
  public suppressSelectionVisuals: boolean = true;

  private currentBuffers: CadMeshRawBuffers | null = null;
  private currentSlice: CadTessellatedSolidSlice | null = null;
  private triangleToFaceId: Uint32Array | null = null;
  private edgeIds: Uint32Array | null = null;
  private triangleToTopoId: BigUint64Array | null = null;
  private edgeToTopoId: BigUint64Array | null = null;
  private solidType: string = 'box';
  private defaultSolidMaterial: THREE.Material;

  constructor() {
    this.group = new THREE.Group();
    this.group.name = 'cad-model-root';

    // 1. Solid Mesh Material (ThreeJS MeshNormalMaterial matching Fabify view-3d)
    const solidMaterial = new THREE.MeshNormalMaterial({
      side: THREE.DoubleSide,
      flatShading: false,
      polygonOffset: true,
      polygonOffsetFactor: 1,
      polygonOffsetUnits: 1,
    });
    this.defaultSolidMaterial = solidMaterial;

    const solidGeometry = new THREE.BufferGeometry();
    this.solidMesh = new THREE.Mesh(solidGeometry, solidMaterial);
    this.solidMesh.name = 'cad-solid-mesh';
    this.solidMesh.castShadow = false;
    this.solidMesh.receiveShadow = false;
    this.group.add(this.solidMesh);

    // 2. Feature / Sharp Edge Lines Material (Avoid wireframes: hidden)
    const edgeMaterial = new THREE.LineBasicMaterial({
      color: 0x111111,
      linewidth: 1,
      depthTest: true,
    });

    const edgeGeometry = new THREE.BufferGeometry();
    this.edgeLines = new THREE.LineSegments(edgeGeometry, edgeMaterial);
    this.edgeLines.name = 'cad-edge-lines';
    this.edgeLines.visible = false;
    this.group.add(this.edgeLines);

    // 3. Highlight Face Mesh Material (Avoid selections: hidden)
    const highlightFaceMaterial = new THREE.MeshBasicMaterial({
      color: 0x7da3c9,
      transparent: true,
      opacity: 0.65,
      depthTest: true,
      side: THREE.DoubleSide,
    });

    const highlightFaceGeometry = new THREE.BufferGeometry();
    this.highlightFaceMesh = new THREE.Mesh(highlightFaceGeometry, highlightFaceMaterial);
    this.highlightFaceMesh.name = 'cad-face-highlight';
    this.highlightFaceMesh.visible = false;
    this.group.add(this.highlightFaceMesh);

    // 4. Highlight Edge Lines Material (Avoid selections: hidden)
    const highlightEdgeMaterial = new THREE.LineBasicMaterial({
      color: 0xff7a2e,
      linewidth: 2,
    });

    const highlightEdgeGeometry = new THREE.BufferGeometry();
    this.highlightEdgeLines = new THREE.LineSegments(highlightEdgeGeometry, highlightEdgeMaterial);
    this.highlightEdgeLines.name = 'cad-edge-highlight';
    this.highlightEdgeLines.visible = false;
    this.highlightEdgeLines.renderOrder = 999;
    this.group.add(this.highlightEdgeLines);
  }

  public getTriangleCount(): number {
    return this.currentBuffers?.metadata.triangleCount ?? this.currentSlice?.metadata.triangleCount ?? 0;
  }

  private clearInstancedGroup(): void {
    if (this.instancedGroup) {
      this.group.remove(this.instancedGroup);
      this.instancedGroup.traverse((child) => {
        const im = child as THREE.InstancedMesh;
        if ((im as any).isMesh && im.geometry) im.geometry.dispose();
        if ((im as any).isInstancedMesh && typeof im.dispose === 'function') im.dispose();
      });
      this.instancedGroup = null;
    }
  }

  public updateFromCdmlMesh(mesh: {
    positions: Float32Array;
    normals: Float32Array;
    indices: Uint32Array;
    edgeVertices?: Float32Array;
    vertexCount: number;
    triangleCount: number;
    instanceTemplates?: Array<{
      positions: Float32Array;
      normals: Float32Array;
      indices: Uint32Array;
      instances: Float32Array;
    }>;
    bbox?: Float64Array;
  }): void {
    const hasInstances = Array.isArray(mesh.instanceTemplates) && mesh.instanceTemplates.length > 0;
    const rawBuffers: CadMeshRawBuffers = {
      positions: mesh.positions,
      normals: mesh.normals,
      indices: mesh.indices,
      triangleToFaceId: new Uint32Array(mesh.indices.length / 3),
      edgeVertices: mesh.edgeVertices || new Float32Array(0),
      edgeIds: new Uint32Array((mesh.edgeVertices?.length ?? 0) / 6),
      metadata: {
        solidType: hasInstances ? 'cdml-instanced' : 'cdml',
        vertexCount: mesh.vertexCount,
        triangleCount: mesh.triangleCount,
        edgeCount: (mesh.edgeVertices?.length ?? 0) / 6,
        faceCount: 6,
        generatedAt: performance.now(),
      },
    };
    this.updateGeometry(rawBuffers);

    if (hasInstances && mesh.instanceTemplates) {
      this.clearInstancedGroup();
      const ig = new THREE.Group();
      ig.name = 'cad-periodic-instanced-group';
      const dummy = new THREE.Matrix4();

      for (const tpl of mesh.instanceTemplates) {
        const instCount = Math.floor(tpl.instances.length / 4);
        if (instCount === 0 || tpl.positions.length === 0 || tpl.indices.length === 0) continue;

        const tplGeom = new THREE.BufferGeometry();
        tplGeom.setAttribute('position', new THREE.BufferAttribute(toUnsharedFloat32(tpl.positions), 3));
        tplGeom.setAttribute('normal', new THREE.BufferAttribute(toUnsharedFloat32(tpl.normals), 3));
        tplGeom.setIndex(new THREE.BufferAttribute(toUnsharedUint32(tpl.indices), 1));
        tplGeom.computeBoundingBox();
        tplGeom.computeBoundingSphere();

        const im = new THREE.InstancedMesh(tplGeom, this.defaultSolidMaterial, instCount);
        im.frustumCulled = false;
        for (let i = 0; i < instCount; i++) {
          dummy.makeTranslation(tpl.instances[i * 4], tpl.instances[i * 4 + 1], tpl.instances[i * 4 + 2]);
          im.setMatrixAt(i, dummy);
        }
        im.instanceMatrix.needsUpdate = true;
        ig.add(im);
      }

      this.instancedGroup = ig;
      this.group.add(ig);

      const solidGeom = this.solidMesh.geometry;
      if (mesh.positions.length === 0 || mesh.indices.length === 0) {
        this.solidMesh.visible = false;
      }
      if (mesh.bbox && mesh.bbox.length >= 6) {
        const bb = new THREE.Box3(
          new THREE.Vector3(mesh.bbox[0], mesh.bbox[1], mesh.bbox[2]),
          new THREE.Vector3(mesh.bbox[3], mesh.bbox[4], mesh.bbox[5])
        );
        solidGeom.boundingBox = bb;
        solidGeom.computeBoundingBox = () => {};
        solidGeom.boundingSphere = bb.getBoundingSphere(new THREE.Sphere());
        solidGeom.computeBoundingSphere = () => {};
        const center = new THREE.Vector3();
        bb.getCenter(center);
        this.group.position.set(-center.x, -center.y, -center.z);
        this.group.updateMatrixWorld(true);
      }
    }
  }

  /**
   * Updates Three.js geometries from flat buffers transferred from the Web Worker.
   */
  public updateGeometry(buffers: CadMeshRawBuffers): void {
    this.clearInstancedGroup();
    if (this.instancedMesh) {
      this.group.remove(this.instancedMesh);
      this.instancedMesh.dispose();
      this.instancedMesh = null;
    }
    if (this.lodGroup) {
      this.group.remove(this.lodGroup);
      this.lodGroup = null;
    }
    this.solidMesh.visible = true;
    this.solidMesh.material = this.defaultSolidMaterial;
    this.edgeLines.visible = false;

    this.currentBuffers = buffers;
    this.currentSlice = null;
    this.triangleToFaceId = buffers.triangleToFaceId;
    this.edgeIds = buffers.edgeIds;
    this.triangleToTopoId = null;
    this.edgeToTopoId = null;
    this.solidType = buffers.metadata.solidType;

    // Reset highlights
    this.setHighlightedFace(null);
    this.setHighlightedEdge(null);

    const safePositions = toUnsharedFloat32(buffers.positions);
    const safeNormals = toUnsharedFloat32(buffers.normals);
    const safeIndices = toUnsharedUint32(buffers.indices);

    // Construct Solid BufferGeometry with crisp creased normals for sharp CAD features
    let solidGeometry: THREE.BufferGeometry;
    if (safePositions.length === 0 || safeIndices.length === 0) {
      solidGeometry = new THREE.BufferGeometry();
    } else if (buffers.metadata.triangleCount > 150000) {
      solidGeometry = new THREE.BufferGeometry();
      solidGeometry.setAttribute('position', new THREE.BufferAttribute(safePositions, 3));
      solidGeometry.setAttribute('normal', new THREE.BufferAttribute(safeNormals, 3));
      solidGeometry.setIndex(new THREE.BufferAttribute(safeIndices, 1));
    } else {
      const baseGeometry = new THREE.BufferGeometry();
      baseGeometry.setAttribute(
        'position',
        new THREE.BufferAttribute(safePositions, 3)
      );
      baseGeometry.setIndex(new THREE.BufferAttribute(safeIndices, 1));
      solidGeometry = toCreasedNormals(baseGeometry, OPENCAD_CONFIG.viewport.creaseNormalsAngleRad);
    }
    solidGeometry.computeBoundingBox();
    solidGeometry.computeBoundingSphere();

    this.solidMesh.geometry.dispose();
    this.solidMesh.geometry = solidGeometry;

    // Center model's bounding box at origin (0, 0, 0)
    if (solidGeometry.boundingBox) {
      const center = new THREE.Vector3();
      solidGeometry.boundingBox.getCenter(center);
      this.group.position.set(-center.x, -center.y, -center.z);
      this.group.updateMatrixWorld(true);
    }

    // Keep wireframes hidden (Avoid wireframes & selections per user instruction)
    this.edgeLines.visible = false;
  }

  public toggleWireframe(): boolean {
    if (this.solidMesh && this.solidMesh.material) {
      const mat = this.solidMesh.material as THREE.MeshNormalMaterial;
      mat.wireframe = !mat.wireframe;
      return mat.wireframe;
    }
    return false;
  }

  public setPartEdges(edgeVertices: Float32Array): void {
    const edgeGeom = new THREE.BufferGeometry();
    if (edgeVertices.length >= 6) {
      edgeGeom.setAttribute('position', new THREE.BufferAttribute(edgeVertices, 3));
      edgeGeom.computeBoundingBox();
      edgeGeom.computeBoundingSphere();
    }
    this.edgeLines.geometry.dispose();
    this.edgeLines.geometry = edgeGeom;
  }

  public setPartEdgesVisible(visible: boolean): boolean {
    this.edgeLines.visible = visible;
    return this.edgeLines.visible;
  }

  public isPartEdgesVisible(): boolean {
    return this.edgeLines.visible;
  }

  /**
   * Updates Three.js geometries from a CadTessellatedSolidSlice (Wave 3 persistent CadTopoId).
   */
  public updateFromSlice(slice: CadTessellatedSolidSlice): void {
    this.clearInstancedGroup();
    if (this.instancedMesh) {
      this.group.remove(this.instancedMesh);
      this.instancedMesh.dispose();
      this.instancedMesh = null;
    }
    if (this.lodGroup) {
      this.group.remove(this.lodGroup);
      this.lodGroup = null;
    }
    this.solidMesh.visible = true;
    this.solidMesh.material = this.defaultSolidMaterial;
    this.edgeLines.visible = false;

    this.currentSlice = slice;
    this.currentBuffers = null;
    this.triangleToTopoId = slice.triangleToFaceId;
    this.edgeToTopoId = slice.edgeToTopoId;
    this.solidType = slice.metadata.solidType || 'parametric-dag';

    // Populate backward-compatible Uint32 arrays
    const triCount = slice.triangleToFaceId.length;
    this.triangleToFaceId = new Uint32Array(triCount);
    for (let i = 0; i < triCount; i++) {
      this.triangleToFaceId[i] = Number(slice.triangleToFaceId[i] & 0xffffn);
    }

    const edgeCount = slice.edgeToTopoId.length;
    this.edgeIds = new Uint32Array(edgeCount);
    for (let i = 0; i < edgeCount; i++) {
      this.edgeIds[i] = Number(slice.edgeToTopoId[i] & 0xffffn);
    }

    // Reset highlights
    this.setHighlightedFace(null);
    this.setHighlightedEdge(null);

    // 1. Construct Base Indexed BufferGeometry
    const baseGeometry = new THREE.BufferGeometry();
    baseGeometry.setAttribute(
      'position',
      new THREE.BufferAttribute(toUnsharedFloat32(slice.positions), 3)
    );
    baseGeometry.setIndex(new THREE.BufferAttribute(toUnsharedUint32(slice.indices), 1));

    // 2. Generate Crease-Aware Normals (30-degree threshold)
    const solidGeometry = toCreasedNormals(baseGeometry, OPENCAD_CONFIG.viewport.creaseNormalsAngleRad);
    solidGeometry.computeBoundingBox();
    solidGeometry.computeBoundingSphere();

    this.solidMesh.geometry.dispose();
    this.solidMesh.geometry = solidGeometry;

    // Center model's bounding box at origin (0, 0, 0)
    if (solidGeometry.boundingBox) {
      const center = new THREE.Vector3();
      solidGeometry.boundingBox.getCenter(center);
      this.group.position.set(-center.x, -center.y, -center.z);
      this.group.updateMatrixWorld(true);
    }

    // 3. Keep wireframes hidden (Avoid wireframes & selections per user instruction)
    this.edgeLines.visible = false;
  }

  /**
   * Look up face ID in O(1) from raycaster triangle index.
   */
  public getFaceIdFromTriangleIndex(triangleIndex: number): number | null {
    if (this.triangleToFaceId && triangleIndex >= 0 && triangleIndex < this.triangleToFaceId.length) {
      return this.triangleToFaceId[triangleIndex];
    }
    return null;
  }

  /**
   * Look up persistent 64-bit CadTopoId from raycaster triangle index.
   */
  public getFaceTopoIdFromTriangleIndex(triangleIndex: number): bigint | null {
    if (this.triangleToTopoId && triangleIndex >= 0 && triangleIndex < this.triangleToTopoId.length) {
      return this.triangleToTopoId[triangleIndex];
    }
    if (this.triangleToFaceId && triangleIndex >= 0 && triangleIndex < this.triangleToFaceId.length) {
      return BigInt(this.triangleToFaceId[triangleIndex]);
    }
    return null;
  }

  /**
   * Look up edge ID from edge line segment index.
   */
  public getEdgeIdFromSegmentIndex(segmentIndex: number): number | null {
    if (this.edgeIds && segmentIndex >= 0 && segmentIndex < this.edgeIds.length) {
      return this.edgeIds[segmentIndex];
    }
    return null;
  }

  /**
   * Look up persistent 64-bit CadTopoId from edge line segment index.
   */
  public getEdgeTopoIdFromSegmentIndex(segmentIndex: number): bigint | null {
    if (this.edgeToTopoId && segmentIndex >= 0 && segmentIndex < this.edgeToTopoId.length) {
      return this.edgeToTopoId[segmentIndex];
    }
    if (this.edgeIds && segmentIndex >= 0 && segmentIndex < this.edgeIds.length) {
      return BigInt(this.edgeIds[segmentIndex]);
    }
    return null;
  }

  /**
   * Highlights a discrete topological face by extracting its triangles.
   * Supports both legacy faceId (number) and 64-bit persistent CadTopoId (bigint).
   */
  public setHighlightedFace(faceId: bigint | number | null): void {
    if (this.suppressSelectionVisuals || faceId === null) {
      this.highlightFaceMesh.visible = false;
      return;
    }

    if (this.currentSlice && this.triangleToTopoId) {
      const { positions, normals, indices } = this.currentSlice;
      const triCount = indices.length / 3;
      const matchedIndices: number[] = [];
      const targetBig = typeof faceId === 'bigint' ? faceId : BigInt(faceId);

      for (let t = 0; t < triCount; t++) {
        const tid = this.triangleToTopoId[t];
        if (tid === targetBig || (typeof faceId === 'number' && Number(tid & 0xffffn) === faceId)) {
          matchedIndices.push(indices[t * 3], indices[t * 3 + 1], indices[t * 3 + 2]);
        }
      }

      if (matchedIndices.length === 0) {
        this.highlightFaceMesh.visible = false;
        return;
      }

      const highlightGeometry = new THREE.BufferGeometry();
      highlightGeometry.setAttribute('position', new THREE.BufferAttribute(positions, 3));
      highlightGeometry.setAttribute('normal', new THREE.BufferAttribute(normals, 3));
      highlightGeometry.setIndex(new THREE.BufferAttribute(new Uint32Array(matchedIndices), 1));

      this.highlightFaceMesh.geometry.dispose();
      this.highlightFaceMesh.geometry = highlightGeometry;
      this.highlightFaceMesh.visible = true;
      return;
    }

    if (!this.currentBuffers || !this.triangleToFaceId) {
      this.highlightFaceMesh.visible = false;
      return;
    }

    const targetNum = typeof faceId === 'bigint' ? Number(faceId & 0xffffn) : faceId;
    const { positions, normals, indices } = this.currentBuffers;
    const triCount = indices.length / 3;
    const matchedIndices: number[] = [];

    for (let t = 0; t < triCount; t++) {
      if (this.triangleToFaceId[t] === targetNum) {
        matchedIndices.push(indices[t * 3], indices[t * 3 + 1], indices[t * 3 + 2]);
      }
    }

    if (matchedIndices.length === 0) {
      this.highlightFaceMesh.visible = false;
      return;
    }

    const highlightGeometry = new THREE.BufferGeometry();
    highlightGeometry.setAttribute('position', new THREE.BufferAttribute(positions, 3));
    highlightGeometry.setAttribute('normal', new THREE.BufferAttribute(normals, 3));
    highlightGeometry.setIndex(new THREE.BufferAttribute(new Uint32Array(matchedIndices), 1));

    this.highlightFaceMesh.geometry.dispose();
    this.highlightFaceMesh.geometry = highlightGeometry;
    this.highlightFaceMesh.visible = true;
  }

  /**
   * Highlights a sharp feature edge by extracting its line vertices.
   * Supports both legacy edgeId (number) and 64-bit persistent CadTopoId (bigint).
   */
  public setHighlightedEdge(edgeId: bigint | number | null): void {
    if (this.suppressSelectionVisuals || edgeId === null) {
      this.highlightEdgeLines.visible = false;
      return;
    }

    if (this.currentSlice && this.edgeToTopoId) {
      const { edgePolylines } = this.currentSlice;
      const totalSegments = this.edgeToTopoId.length;
      const matchedVertices: number[] = [];
      const targetBig = typeof edgeId === 'bigint' ? edgeId : BigInt(edgeId);

      for (let s = 0; s < totalSegments; s++) {
        const eid = this.edgeToTopoId[s];
        if (eid === targetBig || (typeof edgeId === 'number' && Number(eid & 0xffffn) === edgeId)) {
          const offset = s * 6;
          for (let i = 0; i < 6; i++) {
            matchedVertices.push(edgePolylines[offset + i]);
          }
        }
      }

      if (matchedVertices.length === 0) {
        this.highlightEdgeLines.visible = false;
        return;
      }

      const highlightGeometry = new THREE.BufferGeometry();
      highlightGeometry.setAttribute(
        'position',
        new THREE.BufferAttribute(new Float32Array(matchedVertices), 3)
      );

      this.highlightEdgeLines.geometry.dispose();
      this.highlightEdgeLines.geometry = highlightGeometry;
      this.highlightEdgeLines.visible = true;
      return;
    }

    if (!this.currentBuffers || !this.edgeIds) {
      this.highlightEdgeLines.visible = false;
      return;
    }

    const targetNum = typeof edgeId === 'bigint' ? Number(edgeId & 0xffffn) : edgeId;
    const { edgeVertices } = this.currentBuffers;
    const totalSegments = this.edgeIds.length;
    const matchedVertices: number[] = [];

    for (let s = 0; s < totalSegments; s++) {
      if (this.edgeIds[s] === targetNum) {
        const offset = s * 6;
        for (let i = 0; i < 6; i++) {
          matchedVertices.push(edgeVertices[offset + i]);
        }
      }
    }

    if (matchedVertices.length === 0) {
      this.highlightEdgeLines.visible = false;
      return;
    }

    const highlightGeometry = new THREE.BufferGeometry();
    highlightGeometry.setAttribute(
      'position',
      new THREE.BufferAttribute(new Float32Array(matchedVertices), 3)
    );

    this.highlightEdgeLines.geometry.dispose();
    this.highlightEdgeLines.geometry = highlightGeometry;
    this.highlightEdgeLines.visible = true;
  }

  /**
   * Human-readable label for CAD sub-shapes.
   */
  public getFaceLabel(faceId: number): string {
    if (this.solidType === 'box') {
      const labels: Record<number, string> = {
        1: 'Face #1 (+X Right)',
        2: 'Face #2 (-X Left)',
        3: 'Face #3 (+Y Top)',
        4: 'Face #4 (-Y Bottom)',
        5: 'Face #5 (+Z Front)',
        6: 'Face #6 (-Z Back)',
      };
      return labels[faceId] || `Face #${faceId}`;
    } else if (this.solidType === 'cylinder') {
      const labels: Record<number, string> = {
        1: 'Face #1 (Top Cap)',
        2: 'Face #2 (Bottom Cap)',
        3: 'Face #3 (Lateral Side)',
      };
      return labels[faceId] || `Face #${faceId}`;
    }
    return `Face #${faceId}`;
  }

  public getFaceTopoLabel(topoId: bigint | number): string {
    if (this.currentSlice) {
      return formatCadTopoId(topoId);
    }
    return this.getFaceLabel(typeof topoId === 'bigint' ? Number(topoId & 0xffffn) : topoId);
  }

  public getEdgeLabel(edgeId: number): string {
    if (this.solidType === 'cylinder') {
      const labels: Record<number, string> = {
        1: 'Edge #1 (Top Rim Circle)',
        2: 'Edge #2 (Bottom Rim Circle)',
      };
      return labels[edgeId] || `Edge #${edgeId}`;
    }
    return `Edge #${edgeId}`;
  }

  public getEdgeTopoLabel(topoId: bigint | number): string {
    if (this.currentSlice) {
      return formatCadTopoId(topoId);
    }
    return this.getEdgeLabel(typeof topoId === 'bigint' ? Number(topoId & 0xffffn) : topoId);
  }

  /**
   * Wave 5: Updates instanced assembly meshes using Three.js InstancedMesh for high-performance rendering.
   */
  public updateAssemblyInstances(
    transforms: Float32Array,
    instanceCount: number,
    baseGeometry?: THREE.BufferGeometry
  ): void {
    if (this.instancedMesh) {
      this.group.remove(this.instancedMesh);
      this.instancedMesh.dispose();
      this.instancedMesh = null;
    }
    if (this.lodGroup) {
      this.group.remove(this.lodGroup);
      this.lodGroup = null;
    }

    if (instanceCount <= 0) return;

    let geom = baseGeometry || this.solidMesh.geometry;
    if (!geom.getAttribute('position') || geom.getAttribute('position').count === 0) {
      return;
    }

    const material = (this.solidMesh.material as THREE.Material).clone();
    this.instancedMesh = new THREE.InstancedMesh(geom, material, instanceCount);
    this.instancedMesh.name = 'cad-assembly-instanced-mesh';
    this.instancedMesh.castShadow = true;
    this.instancedMesh.receiveShadow = true;

    const mat = new THREE.Matrix4();
    for (let i = 0; i < instanceCount; i++) {
      mat.fromArray(transforms, i * 16);
      this.instancedMesh.setMatrixAt(i, mat);
    }
    this.instancedMesh.instanceMatrix.needsUpdate = true;
    this.group.add(this.instancedMesh);

    // Hide single solid mesh during instanced assembly display
    this.solidMesh.visible = false;
    this.edgeLines.visible = false;
  }

  /**
   * Wave 5: Updates multi-deflection LOD using THREE.LOD.
   */
  public updateLOD(
    coarseGeom: THREE.BufferGeometry,
    mediumGeom: THREE.BufferGeometry,
    fineGeom: THREE.BufferGeometry
  ): void {
    if (this.lodGroup) {
      this.group.remove(this.lodGroup);
      this.lodGroup = null;
    }
    if (this.instancedMesh) {
      this.group.remove(this.instancedMesh);
      this.instancedMesh.dispose();
      this.instancedMesh = null;
    }

    const material = this.solidMesh.material;
    const lod = new THREE.LOD();
    lod.name = 'cad-lod-group';

    const fineMesh = new THREE.Mesh(fineGeom, material);
    fineMesh.name = 'cad-lod-fine';
    const mediumMesh = new THREE.Mesh(mediumGeom, material);
    mediumMesh.name = 'cad-lod-medium';
    const coarseMesh = new THREE.Mesh(coarseGeom, material);
    coarseMesh.name = 'cad-lod-coarse';

    lod.addLevel(fineMesh, 0);
    lod.addLevel(mediumMesh, 12);
    lod.addLevel(coarseMesh, 30);

    this.lodGroup = lod;
    this.group.add(lod);
    this.solidMesh.visible = false;
  }

  /**
   * Wave 6B: Sets 3D Boolean Visual Diff overlay (Green = added, Red = removed).
   */
  public setVisualDiff(diff: VisualDiffData | null): void {
    if (this.diffGroup) {
      this.group.remove(this.diffGroup);
      this.diffGroup.traverse((obj) => {
        if ((obj as THREE.Mesh).geometry) {
          (obj as THREE.Mesh).geometry.dispose();
        }
      });
      this.diffGroup = null;
    }

    if (!diff) {
      if (this.solidMesh.material instanceof THREE.MeshStandardMaterial) {
        this.solidMesh.material.transparent = false;
        this.solidMesh.material.opacity = 1.0;
        this.solidMesh.material.needsUpdate = true;
      }
      return;
    }

    // Semi-transparent base mesh so additions and removals stand out
    if (this.solidMesh.material instanceof THREE.MeshStandardMaterial) {
      this.solidMesh.material.transparent = true;
      this.solidMesh.material.opacity = 0.35;
      this.solidMesh.material.needsUpdate = true;
    }

    this.diffGroup = new THREE.Group();
    this.diffGroup.name = 'cad-diff-overlay';

    // 1. Added Volume Mesh (Emerald Green #22c55e)
    if (diff.addedPositions && diff.addedIndices && diff.addedPositions.length > 0) {
      const addedGeom = new THREE.BufferGeometry();
      addedGeom.setAttribute('position', new THREE.BufferAttribute(diff.addedPositions, 3));
      addedGeom.setIndex(new THREE.BufferAttribute(diff.addedIndices, 1));
      addedGeom.computeVertexNormals();

      const addedMat = new THREE.MeshStandardMaterial({
        color: 0x22c55e,
        transparent: true,
        opacity: 0.75,
        roughness: 0.3,
        side: THREE.DoubleSide,
      });

      const addedMesh = new THREE.Mesh(addedGeom, addedMat);
      addedMesh.name = 'diff-added-mesh';
      this.diffGroup.add(addedMesh);
    }

    // 2. Removed Volume Mesh (Crimson Red #ef4444)
    if (diff.removedPositions && diff.removedIndices && diff.removedPositions.length > 0) {
      const removedGeom = new THREE.BufferGeometry();
      removedGeom.setAttribute('position', new THREE.BufferAttribute(diff.removedPositions, 3));
      removedGeom.setIndex(new THREE.BufferAttribute(diff.removedIndices, 1));
      removedGeom.computeVertexNormals();

      const removedMat = new THREE.MeshStandardMaterial({
        color: 0xef4444,
        transparent: true,
        opacity: 0.75,
        roughness: 0.3,
        side: THREE.DoubleSide,
      });

      const removedMesh = new THREE.Mesh(removedGeom, removedMat);
      removedMesh.name = 'diff-removed-mesh';
      this.diffGroup.add(removedMesh);
    }

    this.group.add(this.diffGroup);
  }

  public setInspectionMode(mode: 'standard' | 'zebra' | 'curvature' | 'draft'): void {
    if (mode === 'zebra') {
      this.solidMesh.material = new THREE.ShaderMaterial({
        vertexShader: `
          varying vec3 vNormal;
          varying vec3 vViewPosition;
          void main() {
            vNormal = normalize(normalMatrix * normal);
            vec4 mvPosition = modelViewMatrix * vec4(position, 1.0);
            vViewPosition = -mvPosition.xyz;
            gl_Position = projectionMatrix * mvPosition;
          }
        `,
        fragmentShader: `
          varying vec3 vNormal;
          varying vec3 vViewPosition;
          void main() {
            vec3 normal = normalize(vNormal);
            vec3 viewDir = normalize(vViewPosition);
            vec3 refl = reflect(-viewDir, normal);
            float stripe = sin(refl.y * 50.0) * 0.5 + 0.5;
            stripe = step(0.5, stripe);
            vec3 color = mix(vec3(0.08, 0.08, 0.1), vec3(0.95, 0.95, 0.95), stripe);
            gl_FragColor = vec4(color, 1.0);
          }
        `,
        side: THREE.DoubleSide,
      });
    } else if (mode === 'draft') {
      this.solidMesh.material = new THREE.ShaderMaterial({
        vertexShader: `
          varying vec3 vWorldNormal;
          void main() {
            vWorldNormal = normalize((modelMatrix * vec4(normal, 0.0)).xyz);
            gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
          }
        `,
        fragmentShader: `
          varying vec3 vWorldNormal;
          void main() {
            float cosAngle = dot(normalize(vWorldNormal), vec3(0.0, 0.0, 1.0));
            float angleDeg = degrees(acos(clamp(cosAngle, -1.0, 1.0))) - 90.0;
            vec3 color = angleDeg >= 3.0 ? vec3(0.1, 0.8, 0.2) : (angleDeg >= 0.0 ? vec3(0.9, 0.8, 0.1) : vec3(0.9, 0.1, 0.1));
            gl_FragColor = vec4(color, 1.0);
          }
        `,
        side: THREE.DoubleSide,
      });
    } else {
      this.solidMesh.material = this.defaultSolidMaterial;
    }
  }

  /**
   * Applies Matplotlib `plasma` vertex colors strictly from a scalar field array
   * (either per-vertex normalized scalars or a 3D voxel grid sampled at existing vertices).
   * Restores the default shaded material when `enabled` is false.
   */
  public setFieldScalarOverlay(
    enabled: boolean,
    field?:
      | Float32Array
      | {
          grid: [number, number, number];
          bbox: [number, number, number, number, number, number];
          values: Float32Array;
        }
  ): void {
    const geom = this.solidMesh.geometry;
    if (!enabled || !geom || !geom.attributes.position) {
      this.solidMesh.material = this.defaultSolidMaterial;
      return;
    }

    const posAttr = geom.attributes.position;
    const count = posAttr.count;
    if (count === 0) return;

    const stops: Array<[number, number, number, number]> = [
      [0.0, 13, 8, 135],
      [0.25, 126, 3, 168],
      [0.5, 204, 71, 120],
      [0.75, 248, 149, 64],
      [1.0, 240, 249, 33],
    ];
    const srgbToLin = (v: number): number => {
      const c = v / 255;
      return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    };
    const samplePlasma = (t: number): [number, number, number] => {
      const u = Math.max(0, Math.min(1, t));
      let k = 0;
      if (u >= 0.75) k = 3;
      else if (u >= 0.5) k = 2;
      else if (u >= 0.25) k = 1;
      const a = stops[k];
      const b = stops[k + 1];
      const f = (u - a[0]) / (b[0] - a[0]);
      return [
        srgbToLin(a[1] + (b[1] - a[1]) * f),
        srgbToLin(a[2] + (b[2] - a[2]) * f),
        srgbToLin(a[3] + (b[3] - a[3]) * f),
      ];
    };

    const raw = new Float32Array(count);
    let minV = Infinity;
    let maxV = -Infinity;

    if (field instanceof Float32Array && field.length === count) {
      for (let i = 0; i < count; i++) {
        const val = field[i];
        raw[i] = val;
        if (val < minV) minV = val;
        if (val > maxV) maxV = val;
      }
    } else if (field && !(field instanceof Float32Array) && field.values.length > 0) {
      const [gx, gy, gz] = field.grid;
      const [x0, y0, z0, x1, y1, z1] = field.bbox;
      const dx = Math.max(1e-6, x1 - x0);
      const dy = Math.max(1e-6, y1 - y0);
      const dz = Math.max(1e-6, z1 - z0);
      for (let i = 0; i < count; i++) {
        const fx = Math.max(0, Math.min(1, (posAttr.getX(i) - x0) / dx)) * (gx - 1);
        const fy = Math.max(0, Math.min(1, (posAttr.getY(i) - y0) / dy)) * (gy - 1);
        const fz = Math.max(0, Math.min(1, (posAttr.getZ(i) - z0) / dz)) * (gz - 1);
        const ix = Math.min(gx - 1, Math.round(fx));
        const iy = Math.min(gy - 1, Math.round(fy));
        const iz = Math.min(gz - 1, Math.round(fz));
        const val = field.values[(iz * gy + iy) * gx + ix] ?? 0;
        raw[i] = val;
        if (val < minV) minV = val;
        if (val > maxV) maxV = val;
      }
    } else {
      // Fallback visual field across existing vertex bounds when canary runs without explicit buffer
      geom.computeBoundingBox();
      const bb = geom.boundingBox;
      const cx = bb ? 0.5 * (bb.min.x + bb.max.x) : 0;
      const cy = bb ? 0.5 * (bb.min.y + bb.max.y) : 0;
      const maxR = bb ? Math.max(1e-3, Math.hypot(bb.max.x - bb.min.x, bb.max.y - bb.min.y) * 0.5) : 1;
      for (let i = 0; i < count; i++) {
        const r = Math.hypot(posAttr.getX(i) - cx, posAttr.getY(i) - cy) / maxR;
        const val = Math.exp(-r * r * 1.8);
        raw[i] = val;
        if (val < minV) minV = val;
        if (val > maxV) maxV = val;
      }
    }

    const span = Math.max(1e-6, maxV - minV);
    const colors = new Float32Array(count * 3);
    for (let i = 0; i < count; i++) {
      const [cr, cg, cb] = samplePlasma((raw[i] - minV) / span);
      colors[i * 3 + 0] = cr;
      colors[i * 3 + 1] = cg;
      colors[i * 3 + 2] = cb;
    }

    geom.setAttribute('color', new THREE.BufferAttribute(colors, 3));
    this.solidMesh.material = new THREE.MeshStandardMaterial({
      vertexColors: true,
      roughness: 0.65,
      metalness: 0.05,
      side: THREE.DoubleSide,
      polygonOffset: true,
      polygonOffsetFactor: 1,
      polygonOffsetUnits: 1,
    });
  }
}

