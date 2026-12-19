cuda_tile.module @m {
  entry @fa_bwd_pre_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %2 = make_tensor_view %1, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11, %12 = get_tile_block_id : tile<i32>
    %13, %14 = load_view_tko weak %3[%6, %7, %11] token=%0 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x64xbf16>, token
    %15 = reshape %13 : tile<1x64x64xbf16> -> tile<64x64xbf16>
    %16 = ftof %15 rounding<nearest_even> : tile<64x64xbf16> -> tile<64x64xf32>
    %17 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %18 = make_tensor_view %17, shape = [16, 128, 64], strides = [8192, 64, 1] : tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>
    %19 = make_partition_view %18 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>
    %20, %21 = load_view_tko weak %19[%6, %7, %11] token=%0 : partition_view<tile=(1x64x64), padding_value = zero, tensor_view<16x128x64xbf16, strides=[8192, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x64xbf16>, token
    %22 = reshape %20 : tile<1x64x64xbf16> -> tile<64x64xbf16>
    %23 = ftof %22 rounding<nearest_even> : tile<64x64xbf16> -> tile<64x64xf32>
    %24 = mulf %16, %23 rounding<nearest_even> : tile<64x64xf32>
    %25 = reduce %24 dim=1 identities=[0.0 : f32] : tile<64x64xf32> -> tile<64xf32> (%26: tile<f32>, %27: tile<f32>) {
      %28 = addf %26, %27 rounding<nearest_even> : tile<f32>
      yield %28 : tile<f32>
    }
    %29 = reshape %25 : tile<64xf32> -> tile<1x64xf32>
    %30 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %31 = make_tensor_view %30, shape = [16, 128, 1], strides = [128, 1, 1] : tensor_view<16x128x1xf32, strides=[128, 1, 1]>
    %32 = make_partition_view %31 : partition_view<tile=(1x64x1), padding_value = zero, tensor_view<16x128x1xf32, strides=[128, 1, 1]>, dim_map=[0, 1, 2]>
    %33, %34 = load_view_tko weak %32[%6, %7, %11] token=%0 : partition_view<tile=(1x64x1), padding_value = zero, tensor_view<16x128x1xf32, strides=[128, 1, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x1xf32>, token
    %35 = reshape %33 : tile<1x64x1xf32> -> tile<64x1xf32>
    %36 = reshape %35 : tile<64x1xf32> -> tile<1x64xf32>
    %37 = cat %36, %29 dim = 0 : tile<1x64xf32>, tile<1x64xf32> -> tile<2x64xf32>
    %38 = reshape %37 : tile<2x64xf32> -> tile<1x2x64xf32>
    %39 = assume div_by<16>, %arg3 : tile<ptr<f32>>
    %40 = make_tensor_view %39, shape = [16, 2, 128], strides = [256, 128, 1] : tensor_view<16x2x128xf32, strides=[256, 128, 1]>
    %41 = make_partition_view %40 : partition_view<tile=(1x2x64), padding_value = zero, tensor_view<16x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>
    %42 = store_view_tko weak %38, %41[%6, %11, %7] token=%0 : tile<1x2x64xf32>, partition_view<tile=(1x2x64), padding_value = zero, tensor_view<16x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
