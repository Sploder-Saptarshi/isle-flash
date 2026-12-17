#pragma once

#include "d3drmrenderer_software.h"

// Renderer for the Flash build: records each frame as a command stream that the
// SWF host (flash/host/Gpu.as) replays on Stage3D. Transform and lighting run
// in its vertex shader.
class Direct3DRMFlashRenderer : public Direct3DRMRenderer {
public:
	Direct3DRMFlashRenderer(DWORD width, DWORD height, D3DLightingModel lightingModel);

	// True once the host has a hardware Stage3D context.
	static bool s_available;

	void PushLights(const SceneLight* lights, size_t count) override;
	void SetProjection(const D3DRMMATRIX4D& projection, D3DVALUE front, D3DVALUE back) override;
	void SetFrustumPlanes(const Plane* frustumPlanes) override {}
	Uint32 GetTextureId(IDirect3DRMTexture* texture, bool isUI, float scaleX, float scaleY) override;
	Uint32 GetMeshId(IDirect3DRMMesh* mesh, const MeshGroup* meshGroup) override;
	HRESULT BeginFrame() override;
	void EnableTransparency() override;
	void SubmitDraw(
		DWORD meshId,
		const D3DRMMATRIX4D& modelViewMatrix,
		const D3DRMMATRIX4D& worldMatrix,
		const D3DRMMATRIX4D& viewMatrix,
		const Matrix3x3& normalMatrix,
		const Appearance& appearance
	) override;
	HRESULT FinalizeFrame() override { return DD_OK; }
	void Resize(int width, int height, const ViewportTransform& viewportTransform) override;
	void Clear(float r, float g, float b) override;
	void Flip() override;
	void Draw2DImage(Uint32 textureId, const SDL_Rect& srcRect, const SDL_Rect& dstRect, FColor color) override;
	void Download(SDL_Surface* target, const SDL_Rect& rect) override;
	void SetDither(bool dither) override {}

private:
	struct Texture {
		Direct3DRMTextureImpl* texture;
		Uint8 version;
		int width, height;
		int potWidth, potHeight;
	};

	void Upload(Uint32 id, SDL_Surface* source, bool isUI);
	void AddTextureDestroyCallback(Uint32 id, IDirect3DRMTexture* texture);
	void AddMeshDestroyCallback(Uint32 id, IDirect3DRMMesh* mesh);

	D3DLightingModel m_lightingModel;
	std::vector<SceneLight> m_lights;
	FColor m_ambient = {0, 0, 0, 0};
	D3DRMMATRIX4D m_projection;
	std::vector<Texture> m_textures;
	std::vector<MeshCache> m_meshs;
};
