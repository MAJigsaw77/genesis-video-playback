#version 460 core

uniform sampler2D uTexture;

in vec2 vTexCoord;

out vec4 fragColor;

void main()
{
	fragColor = texture(uTexture, vTexCoord);
}
