cuda_tile.module @m {
  entry @moe_ggemm_mixtral_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<i32>>, %arg3: tile<ptr<i32>>, %arg4: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg3 : tile<ptr<i32>>
    %3 = make_tensor_view %2, shape = [8], strides = [1] : tensor_view<8xi32, strides=[1]>
    %4 = make_partition_view %3 : partition_view<tile=(1), padding_value = zero, tensor_view<8xi32, strides=[1]>, dim_map=[0]>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8, %9 = load_view_tko weak %4[%5] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<8xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %10 = reshape %8 : tile<1xi32> -> tile<i32>
    %11 = assume div_by<16>, %arg2 : tile<ptr<i32>>
    %12 = make_tensor_view %11, shape = [512], strides = [1] : tensor_view<512xi32, strides=[1]>
    %13 = make_partition_view %12 : partition_view<tile=(64), padding_value = zero, tensor_view<512xi32, strides=[1]>, dim_map=[0]>
    %14, %15 = load_view_tko weak %13[%5] token=%0 : partition_view<tile=(64), padding_value = zero, tensor_view<512xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<64xi32>, token
    %16 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %17 = offset %16, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %18 = make_tensor_view %17, shape = [64, 128], strides = [128, 1] : tensor_view<64x128xbf16, strides=[128, 1]>
    %19 = make_gather_scatter_view %18 : gather_scatter_view<tile=(64x32), padding_value = zero, tensor_view<64x128xbf16, strides=[128, 1]>, sparse_dim=0>
    %20 = constant <f32: 0.0> : tile<64x64xf32>
    %21 = constant <i32: 4> : tile<i32>
    %22 = constant <i32: 1> : tile<i32>
    %23 = for %24 in (%1 to %21, step %22) : tile<i32> iter_values(%25 = %20) -> (tile<64x64xf32>) {
      %26 = constant <i32: 32> : tile<i32>
      %27 = muli %24, %26 : tile<i32>
      %28, %29 = load_view_tko weak %19[%14, %27] token=%0 : gather_scatter_view<tile=(64x32), padding_value = zero, tensor_view<64x128xbf16, strides=[128, 1]>, sparse_dim=0>, tile<64xi32>, tile<i32> -> tile<64x32xbf16>, token
      %30 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
      %31 = make_tensor_view %30, shape = [8, 128, 128], strides = [16384, 128, 1] : tensor_view<8x128x128xbf16, strides=[16384, 128, 1]>
      %32 = make_partition_view %31 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<8x128x128xbf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>
      %33, %34, %35 = get_tile_block_id : tile<i32>
      %36, %37 = load_view_tko weak %32[%10, %24, %34] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<8x128x128xbf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
      %38 = reshape %36 : tile<1x32x64xbf16> -> tile<32x64xbf16>
      %39 = mmaf %28, %38, %25 : tile<64x32xbf16>, tile<32x64xbf16>, tile<64x64xf32>
      continue %39 : tile<64x64xf32>
    }
    %40 = ftof %23 rounding<nearest_even> : tile<64x64xf32> -> tile<64x64xbf16>
    %41 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %42 = make_tensor_view %41, shape = [512, 128], strides = [128, 1] : tensor_view<512x128xbf16, strides=[128, 1]>
    %43 = make_partition_view %42 : partition_view<tile=(64x64), padding_value = zero, tensor_view<512x128xbf16, strides=[128, 1]>, dim_map=[0, 1]>
    %44, %45, %46 = get_tile_block_id : tile<i32>
    %47 = store_view_tko weak %40, %43[%5, %45] token=%0 : tile<64x64xbf16>, partition_view<tile=(64x64), padding_value = zero, tensor_view<512x128xbf16, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
